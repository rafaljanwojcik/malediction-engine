"""S180-B (the owner's ruling: "the bridge numbers what it shows; only the agent seat's own resolutions count"): the
number in `DECISION #N` is this seat's count of the decisions the bridge SHOWED it, one per distinct decision, the
same across a re-send and across the engine asking it again straight off the seat's own refused answer, never
skipping, never the game side's id. Two seats number separately; a reload or a reconnect continues the count; a new
bridge (a new Core) starts at 1.

python -m unittest scripts/agent_bridge/tests/test_s180.py
"""

from __future__ import annotations

import json
import re
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import mirror as MP  # noqa: E402
from core import HAND_GATED, Core  # noqa: E402
from test_core import Fake, menu, prompt  # noqa: E402

ROOT = str(Path(__file__).resolve().parents[3]).replace("\\", "/")
STAMP = "5180b0d1e2f30415"

HEAD = re.compile(r"(?m)^DECISION #(\d+) (\S+)")


def heads(text: str) -> list[tuple[int, str]]:
    return [(int(n), t) for n, t in HEAD.findall(text)]


def sel(i, gen=None):
    d = prompt(i, "action_select_unit", [{"code": "1", "label": "activate M2"}, {"code": "2", "label": "activate M3"}])
    if gen is not None:
        d["gen"] = gen
    return d


class TestS180Numbering(unittest.TestCase):
    def test_n1_the_first_decision_shown_is_1_whatever_the_game_sides_id(self):
        core = Core(Fake([menu(57)]))
        out = core.wait_for_turn(1)
        self.assertEqual(heads(out)[:1], [(1, "action_choose_action")], out)
        self.assertNotIn("#57", out)

    def test_n2_a_re_send_of_the_same_decision_keeps_its_number(self):
        ad = Fake([menu(57)])
        core = Core(ad)
        core.wait_for_turn(1)
        again = core.wait_for_turn(1)
        self.assertIn("DECISION #1 action_choose_action is the one your last reply showed, unchanged", again)
        self.assertIn("DECISION #1 action_choose_action", core.state("brief"))

    def test_n3_decisions_the_bridge_answers_itself_take_no_number(self):
        ad = Fake(
            [
                prompt(5, "die_roll", [{"code": "1", "label": "d20"}, {"code": "2", "label": "reroll"}]),
                dict(prompt(6, "relic_claim_order", [{"code": "1", "label": "only answer"}]), forced=True),
                menu(9),
            ]
        )
        out = Core(ad).wait_for_turn(5)
        self.assertEqual(heads(out), [(1, "action_choose_action")], out)

    def test_n4_a_plan_s_inner_decisions_take_no_number_the_next_shown_is_the_next_number(self):
        ad = Fake([menu(10), menu(11, ap=1), menu(12, ap=0), sel(13)])
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["move 1,2", "attack E1", "end"])
        self.assertIn("plan done", out)
        self.assertIn("DECISION #2 action_select_unit", out)

    def test_n5_a_refused_answer_asked_again_under_a_new_id_keeps_the_number(self):
        # the engine raised the same question again straight off the seat's own answer (the mod's "reraised" refusal:
        # a new id) -- the same decision, asked again
        def refuse(dec, code, value, ad):
            if dec and dec.get("id") == 20 and code == "2":
                return {
                    "delivered": "attack E1",
                    "refused": True,
                    "reason": "the engine refused it: Invalid attack: out of range",
                    "events": [],
                    "next": dict(menu(21), refused=True, refusals=1),
                }
            return None

        ad = Fake([menu(20), dict(menu(21), refused=True, refusals=1)], refuse)
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["attack E1", "end"])
        self.assertIn("REFUSED", out)
        self.assertEqual(heads(out)[-1:], [(1, "action_choose_action")], out)

    def test_n5b_a_refusal_the_mod_marks_on_the_body_after_the_answer_returned_keeps_it_too(self):
        # the answer came back delivered; the re-ask arrived later (the mod's async refusal) with `refused` on its body
        ad = Fake([menu(30), dict(menu(31), refused=True, refusals=1, reason="the engine refused it")])
        core = Core(ad)
        core.wait_for_turn(1)
        ad.queue.pop(0)  # the answer goes out (the plan below is not needed: the next wait reads the re-ask)
        core.cur = None
        core._dno_ans = ((30, None, "action_choose_action"), False)
        out = core.wait_for_turn(1)
        self.assertEqual(heads(out)[:1], [(1, "action_choose_action")], out)

    def test_n6_a_refusal_then_another_kind_of_decision_is_the_next_number(self):
        def refuse(dec, code, value, ad):
            if dec and dec.get("id") == 40:
                return {"delivered": "x", "refused": True, "reason": "no", "events": [], "next": sel(41)}
            return None

        ad = Fake([menu(40), sel(41)], refuse)
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["attack E1"])
        self.assertEqual(heads(out)[-1:], [(2, "action_select_unit")], out)

    def test_n7_a_refusal_of_a_later_plan_step_is_a_new_decision(self):
        # shown #1 (menu 50); the plan moves (menu 51, not shown), its attack there is refused, the engine asks menu
        # 51's question again (52): that is not decision #1 asked again
        def refuse(dec, code, value, ad):
            if dec and dec.get("id") == 51 and code == "2":
                return {
                    "delivered": "attack E1",
                    "refused": True,
                    "reason": "out of range",
                    "events": [],
                    "next": dict(menu(52, ap=1), refused=True, refusals=1),
                }
            return None

        ad = Fake([menu(50), menu(51, ap=1), dict(menu(52, ap=1), refused=True, refusals=1)], refuse)
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["move 1,2", "attack E1", "end"])
        self.assertIn("REFUSED", out)
        self.assertEqual(heads(out)[-1:], [(2, "action_choose_action")], out)

    def test_n8_skips_of_the_game_side_s_id_never_show(self):
        # the same game, the game side's ids with and without gaps (a decision handed to the bot, a re-raise the seat
        # never saw): the agent reads the same replies
        def play(ids):
            ad = Fake([menu(ids[0]), sel(ids[1]), menu(ids[2], unit="M2")])
            core = Core(ad)
            a = core.wait_for_turn(1)
            b = core.act(["end"])
            c = core.act(["activate M2"])
            return [a, b, c]

        self.assertEqual(play([1, 2, 3]), play([1, 5, 9]))
        self.assertEqual(play([7, 8, 9]), play([1, 2, 3]))

    def test_n9_a_reload_or_a_reconnect_continues_the_count(self):
        # before: ids 30, 31 (gen 1); the save was made at 30, the table reloaded: the game side's ids carry on from
        # the save (31 again) under a new generation and a new link epoch -- a new decision, the next number
        ad = Fake(
            [
                dict(menu(30), gen=1, link_epoch=1),
                dict(sel(31, gen=1), link_epoch=1),
                dict(menu(31), gen=2, link_epoch=2),
            ]
        )
        core = Core(ad)
        a = core.wait_for_turn(1)
        b = core.act(["end"])
        c = core.act(["activate M2"])
        self.assertEqual(heads(a)[:1], [(1, "action_choose_action")])
        self.assertEqual(heads(b)[-1:], [(2, "action_select_unit")], b)
        self.assertEqual(heads(c)[-1:], [(3, "action_choose_action")], c)

    def test_n9d_a_reload_re_raising_the_waiting_decision_is_a_new_number(self):
        # the save was made while decision 31 waited: the reloaded game raises it again under the same id (carried on
        # from the save) and a new generation; the answer read before the reload is void (the adapter says "read it
        # again"), so it is shown as a new decision
        ad = Fake([dict(menu(31), gen=1, link_epoch=1)])
        core = Core(ad)
        core.wait_for_turn(1)
        ad.queue[0] = dict(menu(31), gen=2, link_epoch=2)
        out = core.wait_for_turn(1)
        self.assertEqual(heads(out)[:1], [(2, "action_choose_action")], out)

    def test_n9b_a_reconnect_re_sends_the_same_decision_under_its_number(self):
        ad = Fake([dict(menu(30), gen=1, link_epoch=1)])
        core = Core(ad)
        core.wait_for_turn(1)
        ad.queue[0] = dict(menu(30), gen=1, link_epoch=2)  # the mod said hello again and sent it once more
        out = core.wait_for_turn(1)
        self.assertEqual(heads(out)[:1], [(1, "action_choose_action")], out)

    def test_n9c_a_new_bridge_starts_at_1(self):
        ad = Fake([menu(30)])
        Core(ad).wait_for_turn(1)
        out = Core(ad).wait_for_turn(1)
        self.assertEqual(heads(out)[:1], [(1, "action_choose_action")])

    def test_n10_two_seats_number_separately(self):
        # the console's id runs across both seats (1 Red, 2 Blue, 3 Red): each seat reads its own count
        red = Core(Fake([menu(1)]))
        blue = Core(Fake([dict(menu(2), seat="player2")]))
        self.assertEqual(heads(red.wait_for_turn(1))[:1], [(1, "action_choose_action")])
        self.assertEqual(heads(blue.wait_for_turn(1))[:1], [(1, "action_choose_action")])
        red.adapter.queue = [menu(3, unit="M2")]
        red.cur = None
        self.assertEqual(heads(red.wait_for_turn(1))[:1], [(2, "action_choose_action")])

    def test_n11_a_stale_answer_s_error_names_the_shown_number_never_the_game_side_s_id(self):
        def stale(dec, code, value, ad):
            return {"error": "stale decision id 77 (current 78)", "next": {"status": "waiting"}}

        ad = Fake([menu(77)], stale)
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["end"])
        self.assertNotIn("77", out)
        self.assertNotIn("78", out)
        self.assertIn("stale decision #1", out)

    def test_n14_an_adapter_error_is_no_refusal_the_next_decision_is_the_next_number(self):
        # the answer never reached the game (a stale id): the decision now pending is another one, even of one type
        def stale(dec, code, value, ad):
            if dec and dec.get("id") == 70:
                return {"error": "stale decision id 70 (current 71)", "next": menu(71, ap=1)}
            return None

        ad = Fake([menu(70), menu(71, ap=1)], stale)
        core = Core(ad)
        core.wait_for_turn(1)
        core.act(["end"])
        ad.queue = [menu(71, ap=1)]
        core.cur = None
        out = core.wait_for_turn(1)
        self.assertEqual(heads(out)[:1], [(2, "action_choose_action")], out)

    def test_n15_a_routine_answer_after_a_refusal_makes_the_next_menu_a_new_decision(self):
        # shown #1 refused; the bridge then answers a die itself; the menu after it is not #1 asked again
        def refuse(dec, code, value, ad):
            if dec and dec.get("id") == 80:
                return {"delivered": "x", "refused": True, "reason": "no", "events": [], "next": {"status": "waiting"}}
            return None

        ad = Fake([menu(80)], refuse)
        core = Core(ad)
        core.wait_for_turn(1)
        core.act(["attack E1"])
        ad.queue = [prompt(81, "die_roll", [{"code": "1", "label": "d20"}]), menu(82)]
        core.cur = None
        out = core.wait_for_turn(1)
        self.assertEqual(heads(out)[:1], [(2, "action_choose_action")], out)

    def test_n12_the_state_full_repeat_names_the_shown_number(self):
        core = Core(Fake([menu(88)]))
        core.wait_for_turn(1)
        core.state("full")
        out = core.state("full")
        self.assertIn("(decision #1)", out)

    def test_n13_the_first_activator_note_names_the_shown_number(self):
        first = prompt(
            60, "action_first_activator", [{"code": "1", "label": "I go first"}, {"code": "2", "label": "defer"}]
        )
        core = Core(Fake([first, sel(61)]))
        core.wait_for_turn(1)
        core.act(["I go first"])
        out = core.act(["I go first"])
        self.assertIn("answered at #1", out)
        self.assertNotIn("#60", out)


def staged(variant: str) -> list[dict]:
    """tests/s180_fixture.lua's two packets of one game (variant: a hand-gated type of Red's, or "" for none)."""
    from lupa import lua52

    L = lua52.LuaRuntime(unpack_returned_tuples=True, encoding=None)
    L.execute(("package.path = '" + ROOT + "/lua/?.lua;' .. package.path").encode())
    run = L.eval(
        b"function(root, stamp, v) local chunk = assert(loadfile(root .. "
        b"'/scripts/agent_bridge/tests/s180_fixture.lua')) return chunk(root, stamp, v) end"
    )
    t = run(ROOT.encode(), STAMP.encode(), variant.encode())
    out = []
    for i in range(1, len(t) + 1):
        out.append({k.decode(): (v.decode() if isinstance(v, bytes) else v) for k, v in t[i].items()})
    return out


def mirrored(recs: list[dict]) -> list[str]:
    """The bodies the bridge's mirror builds from the snapshots, in order, in one session (as one bridge does)."""
    ms = MP.MirrorSession(root=ROOT, runtime="52", world="botmatch", det="1")
    bodies = []
    for r in recs:
        got = ms.load(r["text"], stamp=STAMP)
        assert got["ok"], got
        b = ms.payload()
        bodies.append(b[0] if isinstance(b, tuple) else b)
        ms.close_decision()
    return bodies


@unittest.skipUnless(MP.available(), "lupa is not installed")
class TestS180MirrorDifferential(unittest.TestCase):
    """The mirror-on half of spec/s180_numbering_spec.lua D1: Red's hand-gated prompt, raised and declined out of
    Blue's sight between Blue's answer and the engine asking Blue the same question again, changes nothing the agent
    reads -- the bodies TTS builds (mirror off) and the bodies the mirror builds from the snapshots (mirror on).
    (The fixture's set-up is hand-built, not a game's: its unit bases are the headless world's defaults, which the
    mirror's world measures another way, so a rim distance differs between the two builds of ONE game here; the
    chained games prove the builds equal on real games. What is compared across the builds is the decision's
    number and refusal.)"""

    @classmethod
    def setUpClass(cls):
        cls.base = staged("")
        cls.base_mirror = mirrored(cls.base)

    @staticmethod
    def head(body: str) -> tuple:
        b = json.loads(body)
        return (b.get("id"), b.get("type"), b.get("refused"), b.get("reason"), b.get("refusals"), b.get("answer_seq"))

    def test_d1m_control_the_re_ask_is_a_refusal_in_both_builds(self):
        self.assertEqual(len(self.base), 2)
        self.assertTrue(self.base[1]["refused"], "without Red's prompt the re-ask is the refusal of Blue's answer")
        self.assertEqual([self.head(b) for b in self.base_mirror], [self.head(r["payload"]) for r in self.base])
        self.assertTrue(json.loads(self.base_mirror[1]).get("refused"))

    def test_d1m_every_hand_gated_type(self):
        for ty in sorted(HAND_GATED):
            with self.subTest(ty=ty):
                recs = staged(ty)
                self.assertEqual([r["refused"] for r in recs], [r["refused"] for r in self.base])
                self.assertEqual([r["payload"] for r in recs], [r["payload"] for r in self.base], "mirror off")
                self.assertEqual(mirrored(recs), self.base_mirror, "mirror on")


if __name__ == "__main__":
    unittest.main()
