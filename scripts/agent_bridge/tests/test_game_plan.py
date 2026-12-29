"""The agent's own game plan (docs/dev/agent_game_plan.md): the switch (AGENT_BRIDGE_GAME_PLAN=1, `serve --game-plan`,
`mcp_server.py --game-plan`, off by default); the start block, the first act's one stop, the round block; `plan
write / amend / material`, the caps and the refusals; the record (trail rows, summary); every existing reply unchanged
while off; and the enemy's starting list exposing nothing hidden.

    python -m unittest scripts.agent_bridge.tests.test_game_plan
"""

from __future__ import annotations

import contextlib
import copy
import io
import json
import lzma
import os
import shutil
import sys
import tempfile
import types
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import core as C  # noqa: E402
import game_plan as G  # noqa: E402
import record_fixtures as rf  # noqa: E402
import threats as T  # noqa: E402
from core import Core  # noqa: E402
from test_core import Fake  # noqa: E402

FIX = Path(__file__).resolve().parent / "fixtures"
REAL = json.loads(lzma.decompress((FIX / "strategy_real.json.xz").read_bytes()).decode())
ENV = (
    "AGENT_BRIDGE_GAME_PLAN",
    "AGENT_BRIDGE_LESSONS",
    "AGENT_BRIDGE_LESSONS_FILE",
    "AGENT_BRIDGE_LOOKUPS",
    "AGENT_BRIDGE_STRATEGY",
    "AGENT_BRIDGE_HINTS_OFF",
    "AGENT_BRIDGE_TUNED_GUIDES",
    "AGENT_BRIDGE_COMMUNITY",
)


def clean_env():
    for k in ENV:
        os.environ.pop(k, None)
    # S407: a game style's content set (Core.set_style) is the module's, not the environment's: back to the host's
    C.set_content_set(None)


def deck30(key: str) -> dict:
    """A standard deck's 30 cards {card: copies}: data/card_effect_tags.json's list (core.standard_deck) holds its
    Seeker and Legacy too, which the game keeps apart from the deck."""
    db = G.db()
    return {k: n for k, n in C.standard_deck(key).items() if db[k].get("card_type") not in ("seeker", "legacy")}


def own_deck_answer(key: str = "griza", hand=()) -> dict:
    """The game side's `deck` answer (lua/agent_view.lua AB.query op "deck": `cards` {card, n, type, cost}) for a
    standard deck less the cards in hand."""
    lst = deck30(key)
    for h in hand:
        lst[h] -= 1
    db = G.db()
    return {
        "cards": [
            {"card": k, "n": n, "type": db[k].get("card_type"), "cost": db[k].get("echo_cost")}
            for k, n in sorted(lst.items())
            if n > 0
        ]
    }


def setup_case() -> tuple[dict, dict, dict]:
    """REAL['low'] (Griza against Polinore: a real view and the game side's own `deck enemy` answer) put back to round
    1's setup, the first placement prompt, two cards in hand; (decision, view, deck enemy)."""
    c = copy.deepcopy(REAL["low"])
    v = c["view"]
    v["round"], v["phase"] = 1, "setup"
    v["units"] = []
    d = {
        "status": "decision",
        "id": 1,
        "seat": v["me"]["seat"],
        "type": "turn:placement:terrain_1",
        "round": 1,
        "options": [{"code": "1", "label": "place here"}, {"code": "2", "label": "place there"}],
    }
    return d, v, c["deck_enemy"]


def plan_core(queue=None, deck_enemy=None, view=None, own=True) -> Core:
    d, v, de = setup_case()
    ad = Fake(queue if queue is not None else [d])
    ad.view_data = view or v
    hand = [h["card"] for h in (view or v)["me"].get("hand") or []]
    ad.query_reply = {"deck": own_deck_answer(hand=hand) if own else {}}
    de = deck_enemy if deck_enemy is not None else de

    def query(op, **kw):
        ad.queries.append((op, kw))
        if op == "deck" and kw.get("name") == "enemy":
            return copy.deepcopy(de)
        return ad.query_reply.get(op, {})

    ad.query = query
    return Core(ad)


def added(text: str) -> list:
    return [ln for ln in text.split("\n") if ln.startswith(G.ADDED_PREFIXES)]


class TestSwitch(unittest.TestCase):
    def setUp(self):
        self._env = mock.patch.dict(os.environ, {})
        self._env.start()
        clean_env()

    def tearDown(self):
        self._env.stop()

    def test_off_by_default(self):
        self.assertFalse(C.game_plan_on())
        self.assertFalse(Core(Fake([])).plan_switch)
        self.assertIsNone(Core(Fake([])).plan)
        os.environ["AGENT_BRIDGE_GAME_PLAN"] = "1"
        self.assertTrue(C.game_plan_on())
        self.assertTrue(Core(Fake([])).plan_switch)
        self.assertIsInstance(Core(Fake([])).plan, G.PlanBook)

    def test_serve_flag_is_hidden_and_sets_the_variable(self):
        import cli

        with contextlib.redirect_stdout(io.StringIO()) as out, self.assertRaises(SystemExit):
            cli.main(["serve", "--help"])
        self.assertNotIn("game-plan", out.getvalue())
        for flag, on in ((None, False), ("--game-plan", True)):
            with tempfile.TemporaryDirectory() as tmp, mock.patch.dict(os.environ, {}):
                clean_env()
                argv = ["--token-file", str(Path(tmp) / "tok"), "serve", "--no-game"] + ([flag] if flag else [])
                said = io.TextIOWrapper(io.BytesIO(), encoding="utf-8")
                with (
                    mock.patch.object(cli, "make_httpd", side_effect=RuntimeError("stop")),
                    contextlib.redirect_stdout(said),
                    self.assertRaises(RuntimeError),
                ):
                    cli.main(argv)
                self.assertEqual(C.game_plan_on(), on, flag)

    def test_the_cli_refuses_plan_while_off(self):
        import cli

        hdr = {"Authorization": "Bearer t", "Content-Type": "application/json", "Host": "127.0.0.1:8765"}
        body = json.dumps({"fn": "plan", "args": {"args": ""}}).encode()
        code, err, _, _ = cli.check_request(hdr, body, "t")
        self.assertEqual((code, err), (400, "unknown function 'plan'"))
        os.environ["AGENT_BRIDGE_GAME_PLAN"] = "1"
        self.assertEqual(cli.check_request(hdr, body, "t")[0], 200)

    def test_the_mcp_server_takes_the_switch(self):
        import mcp_server

        for argv in (["--game-plan"], [], ["--lookups", "--game-plan"]):
            with (
                mock.patch.dict(os.environ, {}),
                mock.patch.object(mcp_server, "Server") as srv,
                mock.patch.object(sys, "stdout", io.TextIOWrapper(io.BytesIO(), encoding="utf-8")),
                mock.patch.object(sys, "stdin", io.TextIOWrapper(io.BytesIO(), encoding="utf-8")),
            ):
                clean_env()
                mcp_server.main(argv)
                self.assertEqual(C.game_plan_on(), "--game-plan" in argv, argv)
                srv.assert_called_once()

    def test_the_mcp_tool_list(self):
        import mcp_server

        self.assertIs(mcp_server.tools_for(False), mcp_server.TOOLS)
        os.environ["AGENT_BRIDGE_GAME_PLAN"] = "1"
        on = {t["name"]: t for t in mcp_server.tools_for(False)}
        off = {t["name"]: t for t in mcp_server.TOOLS}
        self.assertEqual(set(on) - set(off), {"plan"})
        for name in off:
            self.assertEqual(on[name], off[name], name)
        self.assertIn("material", on["plan"]["description"])

    def test_the_handbook(self):
        hb = C.handbook_text("griza")
        self.assertNotIn("## Your game plan", hb)
        os.environ["AGENT_BRIDGE_GAME_PLAN"] = "1"
        on = C.handbook_text("griza")
        self.assertTrue(on.startswith(hb))
        self.assertIn("## Your game plan", on)
        self.assertNotIn("`lessons`", on)
        self.assertLess(len(on) - len(hb), 1500)
        self.assertIn("\n\n## Your game plan\n", on)
        self.assertNotIn("\n\n\n## Your game plan", on, "one blank line before the section")
        import mcp_server

        raw = (HERE / "HANDBOOK.md").read_text(encoding="utf-8")
        self.assertIn("## Your game plan", mcp_server.handbook_file_text(raw))
        clean_env()
        # S292 (H1): the live-only marker lines are never served
        self.assertEqual(mcp_server.handbook_file_text(raw), C._drop_live_only(raw, True))


class TestOff(unittest.TestCase):
    def setUp(self):
        self._env = mock.patch.dict(os.environ, {})
        self._env.start()
        clean_env()

    def tearDown(self):
        self._env.stop()

    def test_the_recorded_goldens(self):
        """Every recorded reply, full and update, with both switches off is the golden text; with them on, the golden
        text plus the added lines only (the start block on a fresh seat's first decision)."""
        gold = rf.load_golden()
        data = rf.load()
        n = 0
        for fx in data["fixtures"]:
            for kind, fn in (("full", rf.render_full), ("update", rf.render_update)):
                g = gold[fx["id"]][kind]
                text, _ = fn(fx)
                self.assertEqual(text, g, (fx["id"], kind))
                os.environ["AGENT_BRIDGE_GAME_PLAN"] = "1"
                os.environ["AGENT_BRIDGE_LESSONS"] = "1"
                try:
                    on, _ = fn(fx)
                finally:
                    clean_env()
                lines = on.split("\n")
                extra = added(on)
                self.assertEqual("\n".join(ln for ln in lines if ln not in extra), g, (fx["id"], kind))
                self.assertLessEqual(len(extra), 2, extra)
                n += 1
        self.assertGreater(n, 400)

    def test_the_recorded_sequences(self):
        """The two recorded games through one core each: off, the golden replies; on, the same plus the start lines
        (the setup plan's in setup, the game plan's at the first R1 deploy decision, or the late line), each once (no
        plan is written there, so no round check)."""
        gold = rf.load_golden()
        for seq in rf.load()["sequences"]:
            key = "seq:" + f"{seq['game']}-{seq['seat']}"
            self.assertEqual([t for _, t, _ in rf.render_sequence(seq)], gold[key])
            os.environ["AGENT_BRIDGE_GAME_PLAN"] = "1"
            try:
                on = [t for _, t, _ in rf.render_sequence(seq)]
            finally:
                clean_env()
            extra = [ln for t in on for ln in added(t)]
            # fix round (review drift #8): the exact lines, in the replies they come in (both games are recorded from
            # the seat's first decision: the setup plan's start line in its first reply, the game plan's at its first
            # R1 deploy decision, reply 12; S313: the setup bid's line at the setup bid, reply 9 or 10)
            want = {
                "seq:v43-player2": [(0, G.SETUP_START_LINE), (9, G.BID_STEP_LINE), (12, G.GAME_START_LINE)],
                "seq:v44-player1": [(0, G.SETUP_START_LINE), (10, G.BID_STEP_LINE), (12, G.GAME_START_LINE)],
            }
            self.assertEqual([(i, ln) for i, t in enumerate(on) for ln in added(t)], want[key], key)
            self.assertEqual([("\n".join(ln for ln in t.split("\n") if ln not in extra)) for t in on], gold[key], key)

    def test_no_query_no_line_no_stop_while_off(self):
        d, v, de = setup_case()
        c = plan_core()
        text = c.wait_for_turn(1.0)
        self.assertEqual(added(text), [])
        self.assertEqual(c.adapter.queries, [])
        self.assertFalse(c.plan_started, "nothing of the plan runs while off")
        self.assertNotIn("game_plan", c.summary())
        out = c.act(["1"])
        self.assertNotIn("PLAN:", out)
        self.assertIn("plan: the game plan is off", c.plan_cmd("write plan x"))


class TestPlanParts(unittest.TestCase):
    def test_a_card_in_neither_list_is_refused(self):
        # (fix round, review drift #7: the three-part Plan is gone; the check lives on in foreign_cards, the lessons')
        own, enemy = C.standard_deck("griza"), C.standard_deck("polinore")
        allowed = G.allowed_cards(own, enemy, ("Griza, Lingering Wound", "Ihreniv"))
        self.assertEqual(G.foreign_cards("Watch Twin Flames on a carrier; hold Somber Surrender.", allowed), [])
        self.assertEqual(
            G.foreign_cards("They may cast Healing Light and Unmake.", allowed), ["Healing Light", "Unmake"]
        )
        # relics and terrain belong to no list and may be named; so may both Seekers and Legacies
        self.assertEqual(G.foreign_cards("Take Helm of Wrath; place Starcast Halls; Ihreniv's Last Wail.", allowed), [])
        # an unknown list (an imported deck): nothing can be proved, nothing is refused
        self.assertEqual(G.foreign_cards("Healing Light", G.allowed_cards(own, None)), [])

    def test_card_names_are_found_exactly(self):
        self.assertEqual(G.card_names_in("hold Somber Surrender for later"), ["Somber Surrender"])
        self.assertEqual(G.card_names_in("hold somber surrender"), [], "case as printed only")
        self.assertEqual(G.card_names_in("Martyr’s Vexillum"), ["Martyr's Vexillum"])
        self.assertEqual(G.card_names_in("Vengeance and Retribution"), ["Vengeance and Retribution"])
        self.assertEqual(G.card_names_in("Unmake the carrier."), [], "a common word at a sentence start")
        self.assertEqual(G.card_names_in("they hold Unmake."), ["Unmake"])
        self.assertEqual(G.card_names_in("Twin Flamesx"), [])
        skill = next(s for s in G._SKILLS or {} if "Retribution" in s and s != "Retribution")
        self.assertNotIn("Retribution", G.card_names_in(f"use {skill} now"))

    def test_the_material_from_real_lists(self):
        d, v, de = setup_case()
        own, enemy = deck30("griza"), C.answer_deck(de)
        sheet = "COMBOS: Griza (to weigh, not orders)"
        th = G.cards_by_effect(T, enemy, v["opp"]["legacy"], False)
        text = G.material_text(
            own=own,
            own_seeker="Griza, Lingering Wound",
            own_legacy="Ihreniv",
            own_note="your starting list",
            enemy=enemy,
            enemy_seeker=de["seeker"],
            enemy_legacy="Runefold Gauntlet",
            enemy_why=None,
            threats_text=th,
            sheet=sheet,
            lessons=False,
        )
        self.assertIn("YOUR DECK: Griza, Lingering Wound with Ihreniv; 30 cards (your starting list)", text)
        self.assertIn("THE ENEMY'S DECK: Polinore, Prime Archivist with Runefold Gauntlet; its 30-card", text)
        self.assertIn("  3x Twin Flames (channel, basic, 2 echo): ", text)
        # (2026-12-24) the sheet left the material: it is in the first decision reply
        self.assertNotIn(sheet, text)
        self.assertNotIn("SHEET", text)
        for ln in text.split("\n"):
            if ln.startswith("  ") and not ln.startswith(("  Griza", "  Ihreniv", "  Polinore", "  Runefold Gauntlet")):
                self.assertLessEqual(len(ln), G.CARD_TEXT_CAP + 12, ln)  # a card line: its whole text is `rules <card>`
        self.assertLess(len(text), 12000)


SETUP_TEXT = (
    "setup\nbid: max 2 for the deploy\ncorner: win -> initiative; lose -> either\nr1: two cheap units to husk_1"
)


class TestWiring(unittest.TestCase):
    """core.py's wiring of the plan book (2026-12-24): the setup plan's start line and first-act stop, the commands,
    the record. The game plan, the round check and the rules: tests/test_plan_wiring.py."""

    def setUp(self):
        self._env = mock.patch.dict(os.environ, {})
        self._env.start()
        clean_env()
        os.environ["AGENT_BRIDGE_GAME_PLAN"] = "1"
        self.trail = []

    def tearDown(self):
        self._env.stop()

    def core(self, **kw) -> Core:
        c = plan_core(**kw)
        c.trail = lambda kind, a, reply: self.trail.append((kind, a))
        return c

    def test_the_start_line_once_and_the_own_list_captured(self):
        c = self.core()
        text = c.wait_for_turn(1.0)
        self.assertEqual(added(text), [G.SETUP_START_LINE])
        self.assertTrue(text.endswith(G.SETUP_START_LINE))
        self.assertEqual(c.plan_own, deck30("griza"))
        self.assertEqual(c.adapter.queries, [("deck", {})])
        again = c.state("full")
        self.assertEqual(added(again), [])

    def test_the_first_act_goes_with_no_plan(self):
        # S296 (the owner, 2026-12-25): the plan never stops a game action; the first act's stop is gone
        c = self.core()
        c.wait_for_turn(1.0)
        c.act(["1"])
        self.assertEqual(len(c.adapter.answers), 1, "sent at once")
        self.assertFalse(c.summary()["game_plan"]["first_act_stopped"])

    def test_a_bang_goes_through_and_a_written_plan_is_never_stopped(self):
        c = self.core()
        c.wait_for_turn(1.0)
        c.act(["1!"])
        self.assertEqual(len(c.adapter.answers), 1)
        c2 = self.core()
        c2.wait_for_turn(1.0)
        self.assertIn("stored", c2.plan_cmd(SETUP_TEXT))
        c2.act(["1"])
        self.assertEqual(len(c2.adapter.answers), 1)
        self.assertFalse(c2.summary()["game_plan"]["first_act_stopped"])

    def test_write_amend_read_and_the_record(self):
        c = self.core()
        c.wait_for_turn(1.0)
        self.assertIn("plan setup: stored as v1", c.plan_cmd(SETUP_TEXT))
        # S303 (M2): a write with something usable is stored; one with nothing usable is still refused
        self.assertIn("REFUSED", c.plan_cmd("setup\ncorner: a lot"))
        self.assertEqual("plan amended: v2 (bid)", c.plan_cmd("amend bid: max 3 for a better corner"))
        self.assertTrue(c.plan_cmd("").startswith("YOUR PLAN (v2):"))
        self.assertIn("PLAN HELP", c.plan_cmd("help"))
        s = c.summary()["game_plan"]
        self.assertEqual(s["versions"], 2)
        self.assertEqual(s["setup_at"], {"round": 1, "decision": 1})
        self.assertEqual((s["amends"], s["reads"], s["refused"]), (1, 1, 1))
        self.assertEqual(s["parts"], ["check", "game", "rules", "setup"])
        rows = [a for k, a in self.trail if k == "plan" and a.get("event")]
        self.assertEqual([r["event"] for r in rows], ["start", "setup_write", "refused", "amend", "read"])
        w = rows[1]
        self.assertEqual((w["round"], w["decision"], w["v"]), (1, 1, 1))
        self.assertEqual(w["fields"]["bid"], "max 2 for the deploy")
        self.assertEqual((rows[3]["v_from"], rows[3]["v_to"], rows[3]["field"]), (1, 2, "bid"))
        cmds = [a for k, a in self.trail if k == "plan" and "text" in a and not a.get("event")]
        self.assertEqual(len(cmds), 3, "each write's own text in a row of its own (no `event`)")

    def test_usage_and_the_old_forms(self):
        c = self.core()
        c.wait_for_turn(1.0)
        self.assertIn("the three parts are gone", c.plan_cmd("write plan Relics."))
        self.assertIn("plan setup", c.plan_cmd("write stuff here"))
        self.assertIn("plan: forms:", c.plan_cmd("frobnicate"))

    def test_the_material(self):
        c = self.core()
        c.wait_for_turn(1.0)
        text = c.plan_cmd("material")
        self.assertIn("YOUR DECK: Griza, Lingering Wound with Ihreniv; 30 cards (your starting list", text)
        self.assertIn("THE ENEMY'S DECK: Polinore, Prime Archivist with Runefold Gauntlet; its 30-card", text)
        self.assertIn("ITS CARDS BY EFFECT", text)
        self.assertNotIn("COMBOS: Griza", text, "the sheet is in the first decision reply (2026-12-24)")
        self.assertNotIn("`lessons`", text)
        self.assertEqual(c.plan_cmd("material enemy").split("\n")[0][:20], "THE ENEMY'S DECK: Po")
        self.assertEqual(c.summary()["game_plan"]["material_reads"], 2)
        self.assertIn("2x Dilemma of Fate (channel, elite, 3 echo): An opponent chooses an effect for you", text)
        self.assertNotIn("None", text)
        self.assertEqual(c.plan_cmd("material sheet"), G.SHEET_MOVED)

    def test_no_check_without_a_game_plan(self):
        d, v, de = setup_case()
        c = self.core()
        c.wait_for_turn(1.0)
        c.plan_cmd(SETUP_TEXT)
        v2 = copy.deepcopy(v)
        v2["round"], v2["phase"] = 2, "action"
        c.adapter.view_data = v2
        c.adapter.queue = [dict(d, id=7, round=2)]
        # S298: the enemy threat list (once, at the first decision past setup) is not a plan check
        self.assertEqual([x for x in added(c.wait_for_turn(1.0)) if not x.startswith("ENEMY THREATS")], [])

    def test_a_new_game_starts_a_new_plan(self):
        c = self.core()
        c.wait_for_turn(1.0)
        c.plan_cmd(SETUP_TEXT)
        c._new_game()
        self.assertTrue(c.plan_switch)
        self.assertFalse(c.plan.written())
        self.assertFalse(c.plan_started)

    def test_a_re_pairing_carries_the_plan(self):
        """C2: the re-paired Core USES the carried plan at once: `plan` shows it before its first decision, a write in
        that window is kept, its first decision shows no start line, its first act is not stopped, and the lessons'
        end line said stays said."""
        from session import carry_numbering

        d, v, de = setup_case()
        c = self.core()
        c.adapter.game_id = "g1"
        c.wait_for_turn(1.0)
        self.assertEqual(c.game_seen, "g1")
        c.plan_cmd(SETUP_TEXT)
        c.lessons_said = True
        new = self.core(queue=[dict(d, id=2)])
        new.adapter.game_id = "g1"
        new.plan_switch = False
        carry_numbering(c, new)
        self.assertTrue(new.plan_switch)
        self.assertTrue(new.lessons_said, "the end line said is carried")
        self.assertIn("SETUP PLAN: ", new.plan_cmd(""), "shown before the new Core's first decision")
        self.assertIn("plan amended: v2", new.plan_cmd("amend r1: one unit to husk_2"))
        self.assertEqual(added(new.wait_for_turn(1.0)), [], "no start line again")
        self.assertEqual(new.plan.setup.fields["r1"], "one unit to husk_2")
        self.assertEqual(new.plan_own, deck30("griza"))
        new.act(["1"])
        self.assertEqual(len(new.adapter.answers), 1, "the first act after a re-pairing is not stopped")
        self.assertFalse(new.plan_first_stop)
        self.assertIsNot(new.plan, c.plan, "a copy: the old Core's plan is not shared")

    def test_a_re_pairing_into_another_game_starts_a_new_plan(self):
        from session import carry_numbering

        d, v, de = setup_case()
        c = self.core()
        c.adapter.game_id = "g1"
        c.wait_for_turn(1.0)
        c.plan_cmd(SETUP_TEXT)
        new = self.core(queue=[dict(d, id=2)])
        new.adapter.game_id = "g2"
        carry_numbering(c, new)
        self.assertEqual(added(new.wait_for_turn(1.0)), [G.SETUP_START_LINE])
        self.assertFalse(new.plan.written())

    def test_a_mid_game_core_does_not_take_its_deck_for_the_start_list(self):
        d, v, de = setup_case()
        v["round"], v["phase"] = 4, "action"
        c = self.core(view=v)
        c.wait_for_turn(1.0)
        self.assertIsNone(c.plan_own)
        self.assertIn("the standard griza list", c.plan_cmd("material mine"))

    def test_a_missing_module(self):
        with mock.patch.dict(sys.modules, {"game_plan": None}):
            c = Core(Fake([]))
        self.assertTrue(c.plan_switch)
        self.assertIsNone(c.plan)
        self.assertIn("not installed", c.plan_cmd(""))


class TestFixRound(unittest.TestCase):
    """The review's findings (B1-B4, C1-C6, D1-D7, E): each test fails on the code before the fix round."""

    def setUp(self):
        self._env = mock.patch.dict(os.environ, {})
        self._env.start()
        clean_env()
        os.environ["AGENT_BRIDGE_GAME_PLAN"] = "1"
        self.trail = []
        self.allowed = G.allowed_cards(deck30("griza"), deck30("polinore"), ("Griza, Lingering Wound", "Ihreniv"))

    def tearDown(self):
        self._env.stop()

    def core(self, **kw) -> Core:
        c = plan_core(**kw)
        c.trail = lambda kind, a, reply: self.trail.append((kind, a))
        return c

    # ------------------------------------------------------------------ B: the card-in-neither-deck refusal
    def test_b2_a_sentence_start_after_any_mark(self):
        for pre in (")", "(1) ", "#1 ", "> ", "— ", "– ", "“", '"', "1. ", "- ", "* ", "2) ", "\n", ": "):
            for name in ("Salvage", "Unmake", "Barter", "Shatter", "Diehard"):
                self.assertEqual(G.card_names_in(f"x {pre}{name} it now"), [], repr(pre + name))
        self.assertEqual(G.card_names_in("they hold Salvage"), ["Salvage"])
        self.assertEqual(G.card_names_in("they hold “Unmake” now"), [], "a quote before it")
        self.assertEqual(G.card_names_in("they may cast Unmake now"), ["Unmake"])

    def test_b3_every_seeker_and_legacy_may_be_named(self):
        text = "Unlike Thundersteps, Polinore has no speed tricks; Andravon, Sigrith Andravos and Kar-Mamok differ."
        self.assertEqual(G.foreign_cards(text, self.allowed), [])

    def test_b4_the_refusal_says_how_to_pass_and_lower_case_passes(self):
        self.assertEqual(G.foreign_cards("Keep a Second Wind of units back.", self.allowed), ["Second Wind"])
        self.assertEqual(G.foreign_cards("Keep a second wind of units back.", self.allowed), [])
        self.assertIn("write them in lower case", G.check_lesson("Forced March decided it.", self.allowed))

    # ------------------------------------------------------------------ C: flow and state
    @unittest.skipUnless(shutil.which("lua"), "SKIPPED: no `lua` on PATH, the real two-seat game did not run")
    def test_c1_two_seats_a_call_before_the_first_decision_caches_nothing(self):
        """A real two-seat game (Griza against Polinore, seed 1): Blue asks for the material and writes a part before
        its first decision; at its first decision its own list is known and the card refusal works."""
        from session import two_seat_sessions

        with tempfile.TemporaryDirectory() as wd:
            game, ss = two_seat_sessions("griza", "polinore", seed=1, workdir=wd)
            try:
                blue = ss["player2"].core
                early = blue.plan_cmd("material")
                self.assertIn("has not reached your first decision", early)
                self.assertIn("stored", blue.plan_cmd(SETUP_TEXT))
                self.assertIsNone(blue._plan_lists_cache, "nothing cached before the first decision")
                red = ss["player1"].core
                red.wait_for_turn(30)
                red.act_fold_s, red.max_wait = 1.0, 2.0  # the act need not wait out Blue's turn
                red.act(["1!"])
                first = blue.wait_for_turn(30)
                self.assertIn("DECISION #1", first)
                mine = blue.plan_cmd("material mine")
                self.assertIn(
                    "YOUR DECK: Polinore, Prime Archivist with Runefold Gauntlet; 30 cards (your starting", mine
                )
                self.assertIn("REFUSED", blue.plan_cmd("game\ntargets: Healing Light"))
                self.assertEqual(blue.plan.summary()["material_reads"], 1, "the early call was not counted")
            finally:
                game.stop()

    def test_c1_a_write_before_the_first_decision_caches_nothing(self):
        """The enemy's list answers before the seat's first decision while its own list is not known yet: nothing is
        cached, so the first decision's own list is used afterwards (material and refusals)."""
        c = self.core()
        self.assertIn("stored", c.plan_cmd(SETUP_TEXT))
        self.assertIsNone(c._plan_lists_cache)
        c.wait_for_turn(1.0)
        self.assertIn("30 cards (your starting list)", c.plan_cmd("material mine"))

    def test_c3_a_core_made_mid_game_never_stops_and_says_one_line(self):
        d, v, de = setup_case()
        v["round"], v["phase"] = 4, "action"
        q = [dict(d, id=40, round=4, type="action_select_unit"), dict(d, id=41, round=4, type="action_select_unit")]
        c = self.core(view=v, queue=q)
        # S298: the enemy threat list comes once with the late line (the game plan's moment for a Core made later)
        first = added(c.wait_for_turn(1.0))
        self.assertEqual([x for x in first if not x.startswith("ENEMY THREATS")], [G.GAME_LATE_LINE])
        self.assertNotIn("!", G.GAME_LATE_LINE)
        c.act(["1"])
        self.assertEqual(len(c.adapter.answers), 1, "no first-act stop in round 4")
        self.assertEqual(added(c.wait_for_turn(1.0)), [], "once")
        c2 = self.core(view=v, queue=[dict(d, id=40, round=4, type="action_select_unit")])
        c2.plan.game = G.GamePlan()
        c2.plan.check["round"] = 4  # written in this round: its first check is the next round's
        self.assertEqual(
            [x for x in added(c2.wait_for_turn(1.0)) if not x.startswith("ENEMY THREATS")],
            [],
            "no line once a game plan is written",
        )

    def test_c4_a_forced_dict_step_and_a_bang_go_through(self):
        # S296: no first-act stop exists any more; every form of the first act goes
        self.assertFalse(hasattr(G, "SETUP_FIRST_ACT_STOP"))
        c = self.core()
        c.wait_for_turn(1.0)
        out = c.act([{"answer": "1", "force": True}])
        self.assertNotIn("GAME PLAN", out)
        self.assertFalse(c.plan_first_stop)
        c2 = self.core()
        c2.wait_for_turn(1.0)
        c2.act(["1!"])
        self.assertEqual(len(c2.adapter.answers), 1, "'!' still goes through")

    def test_c5_material_before_the_first_wait(self):
        c = self.core()
        out = c.plan_cmd("material enemy")
        self.assertIn("the game has not reached your first decision yet", out)
        self.assertNotIn("imported", out)
        self.assertEqual(c.plan.material_reads, 0)
        self.assertEqual(c.adapter.queries, [], "nothing read")

    def test_c6_a_game_plan_written_mid_round_is_first_checked_next_round(self):
        d, v, de = setup_case()
        c = self.core()
        c.wait_for_turn(1.0)

        def show(rnd, did):
            v2 = copy.deepcopy(v)
            v2["round"], v2["phase"] = rnd, "action"
            c.adapter.view_data = v2
            c.adapter.queue = [dict(d, id=did, round=rnd, type="action_select_unit")]
            return c.wait_for_turn(1.0)

        self.assertNotIn(G.CHECK_HEAD, show(3, 2))
        c.act(["1!"])
        out = c.plan_cmd("game\nwin: claims on husk_1 and 40 by R6\nnote: Twin Flames on their archers")
        self.assertIn("stored", out)
        self.assertNotIn(G.CHECK_HEAD, show(3, 3), "not in the round it was first written")
        # S296: no round check each round; S318: with nothing big changed it is not shown again (no timer)
        self.assertNotIn(G.CHECK_HEAD, show(4, 4))
        self.assertNotIn(G.CHECK_HEAD, show(5, 5))

    # ------------------------------------------------------------------ D: the text shown
    def test_d1_new_text_says_game_plan(self):
        """The command is `plan`; the feature is "game plan" in every new text (an act's steps are "a plan")."""
        for t in (G.GAME_START_LINE, G.GAME_LATE_LINE, G.help_text(True, False)):
            body = t[len(G.START_PREFIX) :] if t.startswith(G.START_PREFIX) else t
            self.assertIn("game plan", body.lower(), t)
        self.assertIn("game plan", self._mcp_plan_description())

    def _mcp_plan_description(self):
        import mcp_server

        return mcp_server.PLAN_TOOL["description"]

    def test_d3_material_subtypes_whole_seekers_and_the_table(self):
        c = self.core()
        c.wait_for_turn(1.0)
        text = c.plan_cmd("material")
        self.assertIn("3x Spellbound Gargoyle (unit, Abomination/Spellbound, basic", text)
        self.assertIn("3x Tragedy of Greed (unit, Spirit, basic", text)
        for nm in ("Polinore, Prime Archivist", "Runefold Gauntlet", "Griza, Lingering Wound", "Ihreniv"):
            ln = next(x for x in text.split("\n") if x.startswith("  " + nm + " ("))
            self.assertNotIn("(`rules`)", ln)
            self.assertTrue(ln.endswith(G.card_line(nm, whole=True)[-30:]), ln)
        pol = next(x for x in text.split("\n") if x.startswith("  Polinore, Prime Archivist ("))
        self.assertGreater(len(pol), G.CARD_TEXT_CAP)
        table = c.plan_cmd("material table")
        self.assertTrue(table.startswith("THE TABLE NOW (R1 setup): mastery to win 40;"), table)
        self.assertIn("terrain placed: none", table)
        self.assertIn(table, text)

    def test_d4_threats_counts_are_printed_copies_and_the_lookup_only_with_lookups(self):
        c = self.core()
        c.wait_for_turn(1.0)
        th = c.plan_cmd("material threats")
        self.assertTrue(th.startswith("ITS CARDS BY EFFECT"), th)
        self.assertNotIn("threats deck", th)
        self.assertNotIn(" left", th)
        self.assertIn("Twin Flames x3", th)
        self.assertIn("Demanifest x1", th)
        c.lookups = True
        self.assertIn("`threats deck`", c.plan_cmd("material threats"))

    def test_d5_the_threats_block_quotes_no_card_text_and_the_empty_reply_is_short(self):
        c = self.core()
        c.wait_for_turn(1.0)
        text = c.plan_cmd("material")
        self.assertEqual(text.count("Deal 2 damage to each of them"), 1, "the text once, in the list")
        self.assertEqual(text.count("cancel it before resolving its effects"), 2)  # two cards print it, once each

    def test_d6_the_handbook_sections(self):
        hb = C.handbook_text("griza")
        self.assertNotIn("\n\n\n## Your game plan", hb)
        self.assertNotIn("## Lessons", hb)
        os.environ["AGENT_BRIDGE_LESSONS"] = "1"
        both = C.handbook_text("griza")
        self.assertIn("\n\n## Your game plan\n", both)
        self.assertIn("\n\n## Notes from earlier games\n", both)  # S298: the notes are mined, not written live
        os.environ.pop("AGENT_BRIDGE_GAME_PLAN")
        only = C.handbook_text("griza")
        self.assertNotIn("## Your game plan", only)
        self.assertIn("\n\n## Notes from earlier games\n", only)
        self.assertNotIn("\n\n\n", only[-600:])

    def test_d7_and_m30_event_rows_have_their_own_field(self):
        c = self.core()
        c.wait_for_turn(1.0)
        c.act(["1"])  # S296: sent, no first-act stop row
        self.assertEqual(len(c.adapter.answers), 1)
        c.plan_cmd(SETUP_TEXT)
        c.plan_cmd("amend bid: max 1")
        c.plan_cmd("")
        c.plan_cmd("material mine")
        events = [a.get("event") for k, a in self.trail if k == "plan" and a.get("event")]
        self.assertEqual(events, ["start", "setup_write", "amend", "read", "material"])
        self.assertTrue(all("op" not in a for k, a in self.trail if k == "plan"))
        sw = next(a for k, a in self.trail if a.get("event") == "setup_write")
        self.assertEqual(sw["round"], 1)

    # ------------------------------------------------------------------ E: the HTTP host while off
    def test_m6_lessons_refused_at_the_http_host_while_off(self):
        import cli

        hdr = {"Authorization": "Bearer t", "Content-Type": "application/json", "Host": "127.0.0.1:8765"}
        body = json.dumps({"fn": "lessons", "args": {"args": ""}}).encode()
        self.assertEqual(cli.check_request(hdr, body, "t")[:2], (400, "unknown function 'lessons'"))
        os.environ["AGENT_BRIDGE_LESSONS"] = "1"
        self.assertEqual(cli.check_request(hdr, body, "t")[0], 200)


class TestHiddenInformation(unittest.TestCase):
    """What the enemy's list exposes: its STARTING list (the game side's `deck enemy` answer's printed `n` per card,
    sorted by name), its Seeker and its Legacy. Never the order of its deck, its hand, a face-down card, or what is
    left (`left`, its piles) in the material: the material and the refusal check read `n` alone."""

    def setUp(self):
        self._env = mock.patch.dict(os.environ, {})
        self._env.start()
        clean_env()
        os.environ["AGENT_BRIDGE_GAME_PLAN"] = "1"

    def tearDown(self):
        self._env.stop()

    def test_the_material_reads_the_printed_counts_only(self):
        d, v, de = setup_case()
        other = copy.deepcopy(de)
        for c in other["cards"]:
            c["left"] = 0  # every copy accounted for
        other["cards"].reverse()
        other["discard"] = [{"card": "Twin Flames", "n": 3}]
        other["banished"] = [{"card": "Demanifest", "n": 1}]
        other["on_table"] = []
        other["text"] = "something else"
        texts = []
        for answer in (de, other):
            c = plan_core(deck_enemy=answer)
            c.wait_for_turn(1.0)
            texts.append((c.plan_cmd("material enemy"), c.plan_cmd("material threats"), c._plan_allowed()))
        self.assertEqual(texts[0], texts[1])

    @unittest.skipUnless(
        shutil.which("lua"),
        "SKIPPED: no `lua` on PATH, so the hidden-input game test did not run (the field test above stands)",
    )
    def test_the_enemy_hand_and_deck_order_change_nothing(self):
        """A headless game (Griza against the Normal bot's Polinore, seed 7) at the agent's first decision: the
        enemy's hand and deck order are changed in the game's own state; `plan material` is the same before and after,
        while the hidden zones really changed."""
        from adapter import ConsoleAdapter

        with tempfile.TemporaryDirectory() as wd:
            ad = ConsoleAdapter(p1="griza:hard", p2="polinore:hard", me="player1", seed=7, workdir=wd)
            ad.start()
            try:
                c = Core(ad)
                first = c.wait_for_turn(20)
                self.assertIn(G.SETUP_START_LINE, first)

                def lua(src):
                    return ad._wait(ad._send(src), 30)

                def hidden():
                    return lua(
                        "local o=State.players.player2; local t={} for _,c in ipairs(o.hand or {}) do "
                        "t[#t+1]=tostring(c) end; local k={} for _,c in ipairs(o.deck or {}) do k[#k+1]=tostring(c) end; "
                        'p(table.concat(t,"|").."#"..table.concat(k,"|"))'
                    )

                before, h0 = c.plan_cmd("material"), hidden()
                c._plan_lists_cache = None
                lua(
                    "local o=State.players.player2; if #o.hand == 0 then o.hand[1] = table.remove(o.deck, 1) end; "
                    "local h=o.hand[1]; for i=#o.deck,1,-1 do "
                    "if tostring(o.deck[i])~=tostring(h) then o.hand[1], o.deck[i] = o.deck[i], h; break end end; "
                    "local r={} for i=#o.deck,1,-1 do r[#r+1]=o.deck[i] end; o.deck=r; p('ok')"
                )
                after, h1 = c.plan_cmd("material"), hidden()
                self.assertNotEqual(h0, h1, "the enemy's hidden zones really changed")
                self.assertEqual(before, after)
                self.assertIn("THE ENEMY'S DECK: Polinore, Prime Archivist", before)
                self.assertIn("30-card starting list", before)
            finally:
                ad.stop()


class TestMeasured(unittest.TestCase):
    """The reply characters the switch adds over a recorded game: the start block once, and with a game plan written at
    the start, the whole game plan once in each later round (its own length: at most about 6,000 at the caps)."""

    def test_added_characters_over_a_recorded_game(self):
        """With a game plan written at the start, the switch adds the start line once and one round check block in
        each later round (each well under 1,200 characters); nothing else."""
        with mock.patch.dict(os.environ, {}):
            clean_env()
            seq = max(rf.load()["sequences"], key=lambda s: len(s["steps"]))
            gold = rf.load_golden()["seq:" + f"{seq['game']}-{seq['seat']}"]
            os.environ["AGENT_BRIDGE_GAME_PLAN"] = "1"
            core = rf.new_core(seq["seat"], seq.get("two_seat", True))
            core.plan.game = G.GamePlan()
            core.plan.game.fields = {"win": "claims on husk_1 and husk_2, 40 by R6", "carrier": "none"}
            core.plan.versions.append({"v": 1, "kind": "game", "round": 1, "decision": 1, "fields": {}, "rules": []})
            out = []
            for st in seq["steps"]:
                core.adapter.put(st["decision"], st["view"])
                out.append(core.wait_for_turn(1.0))
        rounds = {st["view"].get("round") for st in seq["steps"]} - {None}
        blocks = [t for t in out if G.CHECK_HEAD in t]
        # S296: shown again only on a big change or after two full rounds, never more than once a round
        self.assertGreater(len(blocks), 0)
        self.assertLessEqual(len(blocks), len([r for r in rounds if r >= 2]))
        for t, g in zip(out, gold, strict=True):
            self.assertLess(len(t) - len(g), 1200)


# ---------------------------------------------------------------------------------------------- the two plans (2026-12-24)
# docs/dev/agent_game_plan.md "Two plans": the setup plan, the game plan, the field anchors and the two text checks, the
# plan book's versions, amends and the round check. The rule parser is plan_rules.parse (package R); these tests give
# their own (fake_parse) so they pin this module alone. Real shapes: planeval game 002 (seed 2, Auric on player1
# against Sigrith), its views at the first R1 deploy decision and the R2 / R3 refreshes, and ten recorded PLAN parts.
PLAN_FIX = json.loads(lzma.decompress((FIX / "plan_s293_002.json.xz").read_bytes()).decode())
HANDBOOK = (HERE / "HANDBOOK.md").read_text(encoding="utf-8")


def guide_of(key: str) -> str:
    import re

    for p in re.split(r"(?m)^(?=## )", (HERE / "DECKS.md").read_text(encoding="utf-8")):
        if p.split("\n", 1)[0].strip().lower() == "## " + key:
            return p
    return ""


def lists_of(mine: str, enemy: str | None) -> dict:
    """Both standard lists as core gives them: the 30 deck cards, the Seekers and Legacies apart (None: hidden)."""
    db = G.db()

    def split(key):
        d = C.standard_deck(key)
        s = next(k for k in d if db[k].get("card_type") == "seeker")
        lg = next(k for k in d if db[k].get("card_type") == "legacy")
        return {k: n for k, n in d.items() if k not in (s, lg)}, s, lg

    o, os_, ol = split(mine)
    out = {"own": o, "own_seeker": os_, "own_legacy": ol, "enemy": None, "enemy_seeker": None, "enemy_legacy": None}
    if enemy:
        e, es, el = split(enemy)
        out.update(enemy=e, enemy_seeker=es, enemy_legacy=el)
    return out


RULE_FORMS_FAKE = (
    (r"^keep \d+ echo\b", 1),
    (r"\bhp >= \d+$", 2),
    (r"\bno lone charge\b", 3),
    (r"\bout of reach of\b", 4),
    (r"\brisk below \d+%$", 5),
    (r"\bwithin \d+\"? of\b", 6),
    (r"^focus\b", 7),
    (r"^bid at most \d+$", 8),
    (r"^claim with\b", 9),
)


def fake_parse(text: str):
    """plan_rules.parse's contract (spec section 3): a Rule (here a dict with its form) or the refusal text."""
    import re

    for rx, form in RULE_FORMS_FAKE:
        if re.search(rx, text, re.I):
            return {"form": form, "text": text}
    return f'"{text}" is no rule form; forms: ' + " | ".join(G.RULE_FORMS)


def view_ctx(n: int = 110, **kw) -> dict:
    """ctx at a recorded 002 view (player1, Auric): its husks and units, both lists, the handbook, the deck guide."""
    v = PLAN_FIX["views"][str(n)]
    ctx = {
        "lists": lists_of("auric", "sigrith"),
        "husks": v["husks"],
        "units": {u["id"]: u["card"] for u in v["units"]},
        "handbook_text": HANDBOOK,
        "guide_text": guide_of("auric"),
        "sheet_text": "",
        "parse_rule": fake_parse,
    }
    ctx.update(kw)
    return ctx


SPEC_GAME = """plan game
win: claims on husk_2 and husk_4 plus the Sigrith kill, 40 by R6
targets: Sigrith Andravos, Citadel Crossbowman
carrier: Cabra Mauler
echo: keep 3 for Rebounding Throw
husks: take husk_2, husk_4; deny husk_1
rule: carriers no lone charge
rule: keep 3 echo
rule: Seeker out of reach of Armored Revenant"""

SPEC_SETUP = """plan setup
terrain: tall pieces between the centre husks and corner 4's exits
husks: one central, one 8" from each long edge; never all on one diagonal
bid: max 2
corner: win -> initiative; lose -> no preference
r1: two cheap fast units to the two nearest husks"""

# five game plans written for game 002 the way the new fields ask (all must pass)
HAND_WRITTEN = (
    SPEC_GAME,
    "win: hold husk_2 and husk_3 from R2 and kill Sigrith Andravos by R7 for 40\n"
    "targets: E4, E2\ncarrier: Cabra Mauler, Twinblades Skirmisher\necho: keep 2 for Valorous Command\n"
    "husks: take husk_2, husk_3; deny husk_4\nrule: carriers out of reach of Citadel Crossbowman",
    "win: 2 claims a round from R2; 40 by R8 on husk_1 and husk_4\ntargets: Citadel Crossbowman\n"
    "carrier: none\nnote: Primal Totem stays behind the Battlemaster so Inspire reaches both. One Totem is spare.",
    "win: Sigrith Andravos dead by R5 (Onslaught with Feral Gauntlets), then husk_2 for 40 by R9\n"
    "targets: Sigrith Andravos\necho: keep 4 for counter\nhusks: take husk_2\nrule: focus Sigrith Andravos",
    "win: out-claim them on husk_1, husk_2 and husk_3, 30 by R5 and 40 by R7\ntargets: E1, E4, Citadel Crossbowman\n"
    "carrier: Astaris Battlemaster\nhusks: husk_1, husk_2 and husk_3 every round",
)


class TestSetupPlan(unittest.TestCase):
    def test_the_spec_form_stored_without_a_bid_rule(self):
        # S313 (why6): the bid is free text; no rule is made from it
        sp = G.SetupPlan()
        ok, reply = sp.write(SPEC_SETUP, {"parse_rule": fake_parse, "v": 1})
        self.assertTrue(ok, reply)
        self.assertEqual(reply, "plan setup: stored as v1 (246 of 600 characters)")
        self.assertIsNone(sp.bid_max)
        self.assertIsNone(sp.rule)
        self.assertEqual(set(sp.fields), {"terrain", "husks", "bid", "corner", "r1"})
        self.assertEqual(sp.notes, [])

    def test_my_corner_is_stored_with_one_line(self):
        sp = G.SetupPlan()
        ok, reply = sp.write("husks: two near my corner\nbid: max 3 spare unit\ncorner: zone\nr1: rush husk_1", {})
        self.assertTrue(ok, reply)
        self.assertEqual(reply.split("\n")[1], G.CORNER_NOTE)
        self.assertEqual(
            G.CORNER_NOTE, "the corner is decided by the setup bid after husk placement: plan husks for either corner"
        )

    def test_refusals(self):
        base = {"bid": "max 2", "corner": "initiative: we strike first", "r1": "two fast units to the husks"}

        def text(**kw):
            f = {**base, **kw}
            return "\n".join(f"{k}: {v}" for k, v in f.items() if v is not None)

        # S303 (M2): what passes is stored and the rest named in one line; refused only when nothing passes
        for t, why in (
            (text(r1=None), "r1 missing"),
            (text(r1=None, corner=None), "corner, r1 missing"),
            (text(corner="whatever comes"), "dropped (1): corner: say what you take if you win the bid"),
            (text(r1="x" * 161), "dropped (1): r1: 161 characters, over 160"),
            (text(terrain="t" * 150, husks="h" * 150, r1="r" * 150, corner="zone " + "c" * 150), "over 600"),
        ):
            ok, reply = G.SetupPlan().write(t, {"parse_rule": fake_parse})
            self.assertTrue(ok, t)
            self.assertTrue(reply.startswith("plan setup: stored"), reply)
            self.assertIn(why, reply, t)
        for t, why in (
            ("plan: win the bid", "no field found"),
            ("", "no field found"),
            ("corner: a lot", "corner: say"),
        ):
            ok, reply = G.SetupPlan().write(t, {"parse_rule": fake_parse})
            self.assertFalse(ok, t)
            self.assertTrue(reply.startswith("plan setup: REFUSED, nothing stored: "), reply)
            self.assertIn(why, reply, t)

    def test_a_pasted_handbook_line_is_refused(self):
        line = next(ln for ln in HANDBOOK.split("\n") if ln.startswith("- Hazardous terrain"))
        ok, reply = G.SetupPlan().write(
            f"terrain: {line[2:120]}\nbid: max 2\ncorner: zone\nr1: husk_1", {"handbook_text": HANDBOOK}
        )
        self.assertTrue(ok, reply)  # S303 (M2): the copied terrain dropped, the rest stored
        self.assertIn("dropped (1): terrain: ", reply)
        self.assertIn("copied from the handbook", reply)


class TestGamePlanFields(unittest.TestCase):
    def test_the_spec_form_and_its_reply(self):
        g = G.GamePlan()
        ok, reply = g.write(SPEC_GAME, view_ctx(v=2))
        self.assertTrue(ok, reply)
        self.assertEqual(
            reply,
            "plan game: stored as v2 (203 of 1,200 characters; 3 rules: 1 carriers no lone charge | 2 keep 3 echo | "
            "3 Seeker out of reach of Armored Revenant)",
        )
        self.assertEqual([r["form"] for r in g.rules], [3, 1, 4])
        self.assertEqual(g.fields["carrier"], "Cabra Mauler")

    def test_five_hand_written_game_specific_plans_pass(self):
        for t in HAND_WRITTEN:
            ok, reply = G.GamePlan().write(t, view_ctx())
            self.assertTrue(ok, f"{reply}\n{t}")

    def test_each_field_without_its_anchor(self):
        no = "plan game: REFUSED, nothing stored: "
        cases = (
            (
                "win: Press every round and keep carriers safe.",
                'win: "Press every round and keep carriers safe." names nothing of this game (a husk, a card, a '
                "unit, a round)",
            ),
            (
                "win: husk_2 by R6\ntargets: their fragile units",
                "targets: names no enemy unit or card (an E-code, or a card of the enemy list: plan material enemy)",
            ),
            ("win: husk_2 by R6\ntargets: Cabra Mauler", "targets: names no enemy unit or card"),
            ("win: husk_2 by R6\ntargets: E1, E2, E3, E4", "targets: names 4 enemy units or cards"),
            ("win: husk_2 by R6\ncarrier: Sigrith Andravos", "carrier: names none of your units or cards"),
            ("win: husk_2 by R6\ncarrier: Cabra Mauler, Primal Totem, Astaris Battlemaster", "at most 2"),
            ("win: husk_2 by R6\ncarrier: M1", "carrier: M1 names no unit on the table now"),
            ("win: husk_2 by R6\ncombos: Onslaught", "unknown field 'combos'"),
            ("win: husk_2 by R6\necho: hold some for Rebounding Throw", "echo: write it as keep <N>"),
            ("win: husk_2 by R6\necho: keep 3 for later", "echo: names no card to keep it for"),
            ("win: husk_2 by R6\nhusks: the central ones", "husks: names no husk id"),
            ("win: husk_2 by R6\nhusks: take husk_5", "husks: husk_5 is no husk on this table"),
            ("win: husk_2 by R6\ntargets: E9", "targets: E9 names no unit on the table now"),
            ("targets: E1", "win missing"),
            ("win: husk_2 by R6\n" + "\n".join(f"rule: keep {i} echo" for i in range(6)), "rules 6 to 6: at most 5"),
            (
                "win: husk_2 by R6\nrule: never feed the blob",
                'rule 1: "never feed the blob" is no rule form; forms: keep <N> echo',
            ),
            ("win: husk_2 by R6\nrule: keep 3 echo " + "x" * 80, "rule 1: 92 characters, over 90"),
            ("win: husk_2 by R6\nwin: husk_3 by R7", "win: given twice"),
        )
        for t, why in cases:
            ok, reply = G.GamePlan().write(t, view_ctx())
            self.assertIn(why, reply, t)
            if t.startswith("win: Press"):
                # nothing usable: refused, nothing stored
                self.assertFalse(ok, t)
                self.assertTrue(reply.startswith(no), reply)
            else:
                # S303 (M2): the fields that pass are stored; the one that does not is named in one line
                self.assertTrue(ok, t)
                self.assertNotIn("REFUSED", reply)
        # S296: the win field needs no round (and any anchor of this game will do): these were refused before
        for t in ("win: take husk_2 and husk_4 early", "win: by R6", "win: husk_2 by R14", "win: husk_2 by R1"):
            ok, reply = G.GamePlan().write(t, view_ctx())
            self.assertTrue(ok, reply)

    def test_with_the_real_plan_rules(self):
        if G.default_rule_parser() is None:
            self.skipTest("plan_rules.py is not installed here")
        g = G.GamePlan()
        ok, reply = g.write(SPEC_GAME, view_ctx(parse_rule=None))
        self.assertTrue(ok, reply)
        self.assertEqual([r["form"] for r in g.rules], [3, 1, 4])
        sp = G.SetupPlan()
        self.assertTrue(sp.write(SPEC_SETUP, {})[0])
        self.assertIsNone(sp.rule, "S313: the setup bid makes no rule")
        ok, reply = G.GamePlan().write("win: husk_2 by R6\nrule: never feed the blob", view_ctx(parse_rule=None))
        self.assertTrue(ok, reply)  # S303 (M2): the rule dropped, the win stored
        self.assertIn('rule 1: "never feed the blob" is no rule form; forms: keep <N> echo', reply)

    def test_carrier_none_and_the_rules_module_missing(self):
        ok, reply = G.GamePlan().write("win: husk_2 by R6\ncarrier: none (all fight)", view_ctx())
        self.assertTrue(ok, reply)
        with mock.patch.object(G, "default_rule_parser", lambda: None):
            ok, reply = G.GamePlan().write("win: husk_2 by R6\nrule: keep 3 echo", view_ctx(parse_rule=None))
        self.assertTrue(ok, reply)  # S303 (M2): the rule dropped, the win stored
        self.assertIn("rule 1: the plan rules are not installed here", reply)

    def test_one_generic_sentence_passes_two_are_refused(self):
        one = "win: 40 by R7 on husk_2. Stay patient."
        self.assertTrue(G.GamePlan().write(one, view_ctx())[0])
        two = "win: 40 by R7 on husk_2. Stay patient. Press every round."
        ok, reply = G.GamePlan().write(two, view_ctx())
        self.assertFalse(ok)
        self.assertIn('win: "Press every round." names nothing of this game', reply)
        self.assertIn("this one holds 2", reply)

    def test_ten_recorded_plan_parts_and_the_anchorless_test(self):
        refused = []
        for r in PLAN_FIX["recorded_plans"]:
            ctx = G.PlanCtx({"lists": lists_of(r["mine"], r["enemy"]), "handbook_text": HANDBOOK})
            why = G.text_checks("plan", r["text"], ctx)
            if why and "names nothing of this game" in why:
                refused.append(r["game"][:3])
        self.assertGreaterEqual(len(refused), 7, refused)
        # measured over all 72 (docs/dev/agent_game_plan.md "The refusal test"): 67 refused; with the loose names of
        # the fix round (review lifecycle #5) 66. Of these ten, 003, 008 and 015 pass (015's bid sentence names
        # "Rogarth", a Seeker's own name, read now; one generic sentence is allowed)
        self.assertEqual(
            sorted(set(r["game"][:3] for r in PLAN_FIX["recorded_plans"]) - set(refused)), ["003", "008", "015"]
        )

    def test_a_pasted_handbook_paragraph_is_refused(self):
        line = next(ln for ln in HANDBOOK.split("\n") if ln.startswith("- Hazardous terrain"))
        ok, reply = G.GamePlan().write(f"win: husk_2 by R6\nnote: {line[2:]}", view_ctx())
        # S303 (M2): the copied note is dropped (named), the win stored
        self.assertTrue(ok, reply)
        self.assertIn("dropped (1): note: ", reply)
        self.assertIn("copied from the handbook, your deck guide or your sheet", reply)
        # S344 (review12 P16 / R38, the owner's rule): a field whose every sentence names this game's things is refused
        # only when half or more of it is copied; 0.48 of it copied is stored, 0.56 refused
        words = line[2:].split()
        own = "Cabra Mauler shoves E1 off husk_2 in R3 while Twinblades Skirmisher waits behind the totem line".split()
        half = " ".join(words[:12] + own[:10])
        share = G.copied_share(half, G.PlanCtx({"handbook_text": HANDBOOK}))
        self.assertTrue(0.35 <= share < 0.5, share)
        ok, reply = G.GamePlan().write(f"win: husk_2 by R6\nnote: {half}", view_ctx())
        self.assertTrue(ok, reply)
        self.assertNotIn("copied", reply)
        more = " ".join(words[:16] + own[:10])
        self.assertTrue(0.5 <= G.copied_share(more, G.PlanCtx({"handbook_text": HANDBOOK})) < 0.7)
        ok, reply = G.GamePlan().write(f"win: husk_2 by R6\nnote: {more}", view_ctx())
        self.assertIn("% of it is copied from the handbook", reply)
        # a field naming nothing of this game keeps the 35% line
        gen_src = next(ln for ln in HANDBOOK.split("\n") if ln.startswith("- Hold back only for a real risk"))[2:]
        gen = " ".join(gen_src.split()[:12] + "we wait behind the big line and then push hard later on".split())
        gshare = G.copied_share(gen, G.PlanCtx({"handbook_text": HANDBOOK}))
        self.assertTrue(0.35 <= gshare < 0.5, gshare)
        self.assertEqual(G.copy_limit(gen, G.PlanCtx({"handbook_text": HANDBOOK})), G.COPY_SHARE)
        why = G.text_checks("note", gen, G.PlanCtx({"handbook_text": HANDBOOK}))
        self.assertIn("% of it is copied from the handbook", why or "")
        third = " ".join(words[:7] + own)
        share = G.copied_share(third, G.PlanCtx({"handbook_text": HANDBOOK}))
        self.assertLess(share, 0.35)
        ok, reply = G.GamePlan().write(f"win: husk_2 by R6\nnote: {third}", view_ctx())
        self.assertTrue(ok, reply)
        self.assertNotIn("dropped", reply)
        # the recorded parts are far below the threshold (median 1.1%, max 4.4% over the 72)
        for r in PLAN_FIX["recorded_plans"]:
            ctx = G.PlanCtx({"handbook_text": HANDBOOK, "guide_text": guide_of(r["mine"])})
            self.assertLess(G.copied_share(r["text"], ctx), 0.1, r["game"])

    def test_the_hidden_enemy_list(self):
        # 075 (Londriel's imported deck as Morrida's enemy): no public list, so any card or E-code is the enemy's
        ctx = {"lists": lists_of("morrida", None), "parse_rule": fake_parse}
        ok, reply = G.GamePlan().write("win: husk_1 by R6\ntargets: Warden's Lancer, Sigrith Andravos", ctx)
        self.assertTrue(ok, reply)
        ok, reply = G.GamePlan().write("win: husk_1 by R6\ntargets: E2", ctx)
        self.assertTrue(ok, reply)

    def test_a_mirror(self):
        ctx = {"lists": lists_of("griza", "griza"), "parse_rule": fake_parse}
        ok, reply = G.GamePlan().write(
            "win: husk_1 by R6\ntargets: Tragedy of Greed\ncarrier: Tragedy of Greed\necho: keep 3 for Somber "
            "Surrender",
            ctx,
        )
        self.assertTrue(ok, reply)

    def test_parse_fields_on_one_line(self):
        f, rules, err = G.parse_fields(
            "win: husk_2 by R6 targets: E4 rule: keep 3 echo rule: carriers no lone charge", G.GAME_FIELDS
        )
        self.assertIsNone(err)
        self.assertEqual(f, {"win": "husk_2 by R6", "targets": "E4"})
        self.assertEqual(rules, [("rule", "keep 3 echo"), ("rule", "carriers no lone charge")])


class TestPlanBook(unittest.TestCase):
    def book(self):
        b = G.PlanBook(parse_rule=fake_parse)
        self.assertTrue(b.write_setup(SPEC_SETUP, view_ctx(), 1, 1)[0])
        snap = G.snapshot(PLAN_FIX["views"]["110"])
        ok, reply = b.write_game(SPEC_GAME, view_ctx(), 1, 9, snap=snap)
        self.assertTrue(ok, reply)
        return b

    def test_versions_and_the_records(self):
        b = self.book()
        self.assertEqual([(x["v"], x["kind"]) for x in b.versions], [(1, "setup"), (2, "game")])
        self.assertTrue(b.complete())
        ev = b.drain_events()
        self.assertEqual([e["event"] for e in ev], ["setup_write", "game_write"])
        self.assertEqual(ev[1]["rules"][0], {"n": 1, "text": "carriers no lone charge", "form": 3})
        self.assertEqual((ev[1]["round"], ev[1]["decision"], ev[1]["v"]), (1, 9, 2))
        self.assertEqual(b.drain_events(), [])
        self.assertEqual(
            [(r["n"], r["text"], r["kind"]) for r in b.rules()],
            [
                (1, "carriers no lone charge", "game"),
                (2, "keep 3 echo", "game"),
                (3, "Seeker out of reach of Armored Revenant", "game"),
            ],
        )

    def test_a_refused_write_stores_nothing(self):
        b = self.book()
        ok, reply = b.write_game("win: Press every round.", view_ctx(), 2, 20)
        self.assertFalse(ok)
        self.assertEqual(b.v, 2)
        self.assertIn("Cabra Mauler", b.game.fields["carrier"])
        self.assertEqual(b.drain_events()[-1]["event"], "refused")

    def test_amends_and_their_limit(self):
        b = self.book()
        self.assertEqual(
            b.apply("plan amend echo: keep 2 for Valorous Command", view_ctx(), 2, 21),
            (True, "plan amended: v3 (echo)"),
        )
        self.assertEqual(b.game.fields["echo"], "keep 2 for Valorous Command")
        self.assertEqual(b.apply("plan rule 2: keep 2 echo", view_ctx(), 2, 21), (True, "plan amended: v4 (rule 2)"))
        ok, reply = b.apply("plan amend targets: Primal Totem", view_ctx(), 2, 21)
        self.assertFalse(ok)
        self.assertIn("REFUSED, nothing changed: targets: names no enemy unit or card", reply)
        ok, reply = b.apply("plan rule 1 off", view_ctx(), 2, 21)
        self.assertEqual((ok, reply), (True, "plan amended: v5 (rule 1 off; the rules after it move up one)"))
        self.assertEqual([r["n"] for r in b.game.rules], [1, 2])
        ok, reply = b.apply("plan amend husks: take husk_3", view_ctx(), 2, 21)
        self.assertEqual((ok, reply), (False, "plan amend: 3 changes this round already; the plan is kept as v5"))
        self.assertEqual(
            b.apply("plan amend husks: take husk_3", view_ctx(), 3, 30), (True, "plan amended: v6 (husks)")
        )
        ok, reply = b.apply("plan rule 3: never feed the blob", view_ctx(), 3, 30)
        self.assertFalse(ok)
        self.assertIn('plan rule 3: REFUSED: "never feed the blob" is no rule form; forms: keep <N> echo', reply)
        ev = [e for e in b.drain_events() if e["event"] == "amend"]
        self.assertEqual(
            ev[0],
            {
                "event": "amend",
                "round": 2,
                "decision": 21,
                "v_from": 2,
                "v_to": 3,
                "field": "echo",
                "old": "keep 3 for Rebounding Throw",
                "new": "keep 2 for Valorous Command",
            },
        )
        self.assertEqual(b.summary()["amends"], 2)
        self.assertEqual(b.summary()["rules_set"], 1)

    def test_a_setup_plan_amended_before_the_game_plan(self):
        b = G.PlanBook(parse_rule=fake_parse)
        b.write_setup(SPEC_SETUP, {}, 1, 1)
        self.assertEqual(b.apply("plan amend bid: max 4", {}, 1, 2), (True, "plan amended: v2 (bid)"))
        self.assertEqual(b.rules(), [], "S313: the setup bid makes no rule")
        ok, reply = b.apply("plan amend corner: low", {}, 1, 2)
        self.assertFalse(ok)
        self.assertIn("corner: say what you take", reply)

    def test_the_reshow_and_plan_keep(self):
        # S296: no round check waits for an answer: the plan is shown again on a big change; `plan keep` is a no-op
        b = self.book()
        self.assertFalse(hasattr(b, "act_gate"))
        self.assertIsNone(b.reshow(G.snapshot(PLAN_FIX["views"]["209"]), 1, 20), "never in R1")
        b.snap = G.snapshot(PLAN_FIX["views"]["209"])
        b.versions[-1]["round"] = 2
        block = b.reshow(G.snapshot(PLAN_FIX["views"]["350"]), 3, 50)
        self.assertTrue(block.startswith(G.CHECK_HEAD + "R3, plan v2): "), block)
        self.assertIn("mastery lead +10 -> -14", block)
        self.assertIn("carrier M2 (Twinblades Skirmisher) gone (defeated or removed)", block)  # S313 (L31)
        self.assertFalse(b.check_open())
        self.assertIsNone(b.reshow(G.snapshot(PLAN_FIX["views"]["350"]), 3, 51), "once: measured from the show")
        self.assertEqual(b.apply("plan keep", {}, 3, 50), (True, G.NO_CHECK_KEEP))
        self.assertEqual(b.keeps, {"explicit": 0, "implicit": 0})
        self.assertEqual(
            G.split_plan_steps(["plan keep", "plan amend echo: keep 1 for counter", "pass the bid"]),
            (["plan keep", "plan amend echo: keep 1 for counter"], ["pass the bid"]),
        )
        # S303 (B1): a plan step after a game step is taken out too
        self.assertEqual(G.split_plan_steps(["1", "plan keep"]), (["plan keep"], ["1"]))

    def test_the_check_block_on_the_recorded_r2_r3_pair(self):
        b = self.book()
        b.open_check(G.snapshot(PLAN_FIX["views"]["209"]), 2, 30)
        b.note_nudge(2, 1, form=3, step="charge E1", decision=33)
        b.note_override(2, 1, step="charge E1", dno=33)
        text = b.open_check(G.snapshot(PLAN_FIX["views"]["350"]), 3, 50)
        self.assertEqual(
            text.split("\n"),
            [
                'GAME PLAN CHECK (R3, plan v2; put "plan keep" first in your next act, or "plan amend <field>: <text>" / '
                '"plan rule <n>: <rule>" / "plan rule <n> off"):',
                "  win: claims on husk_2 and husk_4 plus the Sigrith kill, 40 by R6",
                "  targets: Sigrith Andravos (E4), Citadel Crossbowman (E2, E3)",
                "  carrier: Cabra Mauler (M3) | echo: keep 3 for Rebounding Throw | husks: take husk_2, husk_4; deny "
                "husk_1",
                "  rules: 1 carriers no lone charge | 2 keep 3 echo | 3 Seeker out of reach of Armored Revenant (E1)",
                "SINCE R2: enemy new: E5 Warfront Commander; enemy gone: none; you lost: M2 Twinblades Skirmisher "
                "(carrier);",
                "  mastery lead -14 (R2 +10); echo you 12, enemy 8; deck clock: both short at the R13 Refresh "
                "(unchanged)",
                "  rule nudges in R2: rule 1 at 'charge E1' (sent again: overridden)",
            ],
        )
        self.assertLess(len(text), 900)
        shown = [e for e in b.drain_events() if e["event"] == "check_shown"][-1]
        self.assertEqual(shown["deltas"]["own_lost"], {"M2": "Twinblades Skirmisher"})
        self.assertEqual(shown["deltas"]["enemy_new"], {"E5": "Warfront Commander"})
        self.assertEqual(b.summary()["nudges"], {"by_form": {"3": 1}})
        self.assertEqual(b.summary()["overrides"], {"by_form": {"3": 1}})

    def test_a_named_unit_gone(self):
        then = G.snapshot(PLAN_FIX["views"]["209"])
        now = G.snapshot(PLAN_FIX["views"]["350"])
        self.assertEqual(
            G.resolve_names("Twinblades Skirmisher and M2 lead; E1 stays", now, then),
            "Twinblades Skirmisher (gone) and M2 (gone) lead; E1 stays",
        )

    def test_the_snapshot_shape(self):
        s = G.snapshot(PLAN_FIX["views"]["209"])
        self.assertEqual(
            s,
            {
                "round": 2,
                "enemy": {
                    "E1": "Armored Revenant",
                    "E2": "Citadel Crossbowman",
                    "E3": "Citadel Crossbowman",
                    "E4": "Sigrith Andravos",
                },
                "own": {"M1": "Astaris Battlemaster", "M3": "Cabra Mauler", "M2": "Twinblades Skirmisher"},
                "carriers": ["M3", "M2"],
                "seeker": [],
                "lead": 10,
                "echo_me": 8,
                "echo_opp": 8,
                "deck_short": {"me": 13, "opp": 13},
            },
        )

    def test_carried_state_reads(self):
        b = self.book()
        again = G.PlanBook.from_dict(json.loads(json.dumps(b.to_dict())), parse_rule=fake_parse)
        self.assertEqual(again.to_dict(), b.to_dict())
        self.assertEqual(again.rules()[0]["rule"], {"form": 3, "text": "carriers no lone charge"})  # S313: no rule 0
        self.assertIs(G.PlanBook.adopt(b), b)
        # an older connector's three-part plan in a re-paired game's PLAN_STATE (its shape: parts, written_at)
        old = types.SimpleNamespace(
            parts={"plan": "Win by relics."}, written_at={"round": 1, "decision": 1}, reads=0, material_reads=0
        )
        nb = G.PlanBook.adopt(old)
        self.assertEqual(nb.legacy, {"plan": "Win by relics."})
        self.assertEqual(nb.versions[0]["kind"], "legacy")
        self.assertIn("PLAN: Win by relics.", nb.text())
        self.assertFalse(nb.written())
        self.assertIsInstance(G.PlanBook.adopt(None), G.PlanBook)

    def test_the_read_back(self):
        b = self.book()
        t = b.text()
        self.assertTrue(t.startswith("YOUR PLAN (v2):"), t)
        self.assertIn("SETUP PLAN: terrain: ", t)
        self.assertIn("  rule 3: Seeker out of reach of Armored Revenant", t)
        self.assertIn("plan help", G.PlanBook().text())


class TestPlanBookStopsAndOldNames(unittest.TestCase):
    def test_no_first_act_stop_and_no_check_stop(self):
        # S296 (the owner, 2026-12-25): nothing of the plan stops a game action
        b = G.PlanBook(parse_rule=fake_parse)
        self.assertFalse(hasattr(b, "first_act_stop"))
        for name in ("SETUP_FIRST_ACT_STOP", "GAME_FIRST_ACT_STOP", "CHECK_STOP", "CHECK_IMPLICIT"):
            self.assertFalse(hasattr(G, name), name)

    def test_the_names_core_uses_today_are_kept(self):
        # core.py, session.py and cli.py call these until package C rewires core (docs/dev/agent_game_plan.md)
        for name in (
            "PARTS",
            "STEP_TYPE",
            "STEP_NONE",
            "START_LESSONS",
            "LESSONS_END_LINE",
            "LESSON_CAP",
            "help_text",
            "material_text",
            "cards_by_effect",
            "table_text",
            "db",
            "allowed_cards",
            "deck_fingerprint",
            "lessons_path",
            "lessons_view",
            "check_lesson",
            "make_entry",
            "add_lesson",
            "matchup_rows",
            "ask_needed",
            "ask_text",
            "split_consolidated",
            "check_consolidated",
            "consolidate_lessons",
            "import_lessons",
            "ALREADY_STORED",
            "foreign_cards",
            "START_PREFIX",
        ):
            self.assertTrue(hasattr(G, name), name)
        # (fix round, review drift #7) the three-part Plan and its texts are gone
        for name in ("Plan", "START_LINE", "LATE_LINE", "FIRST_ACT_STOP", "STEP_ACT_STOP", "STEP_DONE_LINE",
                     "step_line", "SHOWN_HEAD", "SHOWN_AMEND", "PART_CAP", "PART_NAMES", "empty_text", "SHEET_SHAPES"):  # fmt: skip
            self.assertFalse(hasattr(G, name), name)


class TestLooseAnchors(unittest.TestCase):
    """Fix round (review lifecycle #5): the fields' anchors read a pilot's wording of this game's cards (any case, a
    Seeker's own name, plurals, "the <unit>", "husk 2", an enemy card in an echo line); text naming nothing of this
    game is still refused. The cases are the reviewer's probe (Thundersteps against Sigrith)."""

    @classmethod
    def setUpClass(cls):
        own, en = deck30("thundersteps"), deck30("sigrith")
        cls.ctx = G.PlanCtx(
            {
                "lists": {"own": own, "enemy": en, "own_seeker": "Thundersteps", "own_legacy": None,
                          "enemy_seeker": "Sigrith Andravos", "enemy_legacy": None},
                "husks": ["husk_1", "husk_2", "husk_3", "husk_4", "husk_5"],
            }
        )  # fmt: skip

    def test_now_accepted(self):
        for field, text in (
            ("targets", "Sigrith"),
            ("targets", "their Knights of Astaris"),
            ("targets", "knight of astaris, herald of salvation"),
            ("targets", "Citadel Crossbowmen"),
            ("carrier", "the Maulers"),
            ("echo", "keep 2 to answer their Enforce Balance"),
            ("husks", "husk 2 and husk 4"),
            ("husks", "Husk_3"),
        ):
            with self.subTest(field=field, text=text):
                self.assertIsNone(G.GamePlan.check_field(field, text, self.ctx))

    def test_still_refused(self):
        for field, text in (
            ("targets", "the archers"),
            ("carrier", "the strongest one"),
            ("husks", "take the two husks near my corner"),
            ("echo", "keep 2 for later"),
            ("note", "Be patient. Trade well. Win."),
        ):
            with self.subTest(field=field, text=text):
                self.assertIsNotNone(G.GamePlan.check_field(field, text, self.ctx))

    def test_husk_ids_read_as_husk_n(self):
        self.assertEqual(G._husk_ids("husk 2, Husk_4 and husk5"), ["husk_2", "husk_4", "husk_5"])

    def test_an_unknown_husk_is_still_refused(self):
        self.assertIn("husk_9 is no husk", G.GamePlan.check_field("husks", "husk 9", self.ctx))


class TestRulesNoListUnchecked(unittest.TestCase):
    """Fix round (review rules #7): with a deck list not known any name parses; a rule line no card can match is
    stored with the note that it cannot be checked (the reviewer's lines), a matching one with none."""

    def test_the_note(self):
        b = G.PlanBook()
        ok, reply = b.write_game(
            # S318: the focus form is retired (a new write refuses it): form 4 names the enemy instead
            "game\nwin: claims on husk_1 for 40 by R6\nrule: M1 out of reach of E2 and E4\n"
            "rule: Seeker out of reach of Polinore first\n"
            "rule: Seeker within 6 inches of a Tragedy of Greed\nrule: carriers out of reach of Polinore",
            {"lists": {}},
        )
        self.assertTrue(ok, reply)
        self.assertIn('rule 1 stored, but cannot be checked: "E2 and E4" names no card', reply)
        self.assertIn('rule 2 stored, but cannot be checked: "Polinore first" names no card', reply)
        self.assertIn("rule 3 stored, but cannot be checked: ", reply)
        self.assertNotIn("rule 4 stored, but", reply)
        ok, reply = b.set_rule(1, "M1 out of reach of any enemy", {"lists": {}}, 2, 1)
        self.assertTrue(ok, reply)
        self.assertIn("rule 1 stored, but cannot be checked", reply)

    def test_with_the_lists_they_are_refused_as_before(self):
        own, en = deck30("polinore"), deck30("griza")
        ok, reply = G.PlanBook().write_game(
            "game\nwin: claims on husk_1 for 40 by R6\nrule: focus Polinore first", {"lists": {"own": en, "enemy": own}}
        )
        # S303 (M2): the rule is dropped (named in one line), the win stored
        self.assertTrue(ok, reply)
        self.assertIn("dropped (1): rule 1: ", reply)


class TestPlanHelp(unittest.TestCase):
    def test_short_and_full(self):
        short = G.help_text(True, False)
        self.assertLess(len(short), 620, len(short))
        self.assertIn("plan setup", short)
        self.assertIn("plan game", short)
        self.assertIn("plan help", short)
        full = G.plan_help_full()
        for x in (
            "bid: <optional",
            "corner:",
            "r1:",
            "win:",
            "targets:",
            "carrier:",
            "echo: keep <N>",
            "rule:",
            "note:",
        ):
            self.assertIn(x, full)
        for f in G.RULE_FORMS:
            self.assertIn(f, full)
        self.assertIn(
            "THE SETUP BID: each seat bids a card from its hand; the winner picks the corner or round-1 initiative and "
            "the other seat gets the other; every bid card is banished (no echo is spent).",
            full,
        )

    def test_no_hardcoded_bid_record(self):
        # S298: the stale "35 of 72" line is gone; the bid's measured fact is a note of the mined store, at the bid
        src = (HERE / "game_plan.py").read_text(encoding="utf-8")
        self.assertEqual(src.count("35 of 72"), 0)
        self.assertNotIn("35 of 72", G.plan_help_full())
        self.assertFalse(hasattr(G, "BID_FACT"))
        self.assertNotIn("35", G.help_text(True, True))

    def test_the_agent_is_the_agent(self):
        for t in (G.help_text(True, True), G.plan_help_full(), G.SETUP_START_LINE, G.GAME_START_LINE, G.NO_CHECK_KEEP):
            for w in ("Claude", "the bot"):
                self.assertNotIn(w, t)


if __name__ == "__main__":
    unittest.main()
