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
)


def clean_env():
    for k in ENV:
        os.environ.pop(k, None)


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
        self.assertIsInstance(Core(Fake([])).plan, G.Plan)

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
        """The two recorded games through one core each: off, the golden replies; on, the same plus the start block
        once (no plan is written there, so no round reminder)."""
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
            self.assertEqual(extra, [G.START_LINE], key)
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
    def test_write_replace_amend_and_read(self):
        p = G.Plan()
        self.assertTrue(p.text().startswith("No game plan written yet"))
        ok, msg = p.write("plan", "Win on relics by round 5.", 1, 1, None)
        self.assertTrue(ok, msg)
        ok, _ = p.write("plan", "Win on kills by round 6.", 1, 2, None)
        self.assertEqual(p.parts["plan"], "Win on kills by round 6.")
        ok, _ = p.amend("plan", "Their Seeker is out early.", 3, 9, None)
        self.assertEqual(p.parts["plan"], "Win on kills by round 6.\n[R3] Their Seeker is out early.")
        self.assertEqual(p.text("plan"), "PLAN: Win on kills by round 6.\n[R3] Their Seeker is out early.")
        full = p.text()
        self.assertTrue(full.startswith("YOUR GAME PLAN (first written at decision #1, R1; 1 amend):"))
        self.assertIn("COMBOS: (not written: `plan write combos <text>`)", full)
        self.assertEqual(p.summary()["chars"], {"plan": len(p.parts["plan"]), "combos": 0, "threats": 0})
        self.assertEqual((p.writes, p.amends), (2, 1))

    def test_the_cap(self):
        self.assertLessEqual(G.PART_CAP * len(G.PARTS), 6000)
        p = G.Plan()
        ok, msg = p.write("combos", "x" * (G.PART_CAP + 1), 1, 1, None)
        self.assertFalse(ok)
        self.assertIn(f"{G.PART_CAP + 1:,} characters, over its cap of {G.PART_CAP:,}", msg)
        self.assertNotIn("combos", p.parts)
        p.write("combos", "x" * (G.PART_CAP - 5), 1, 1, None)
        ok, msg = p.amend("combos", "more words", 2, 4, None)
        self.assertFalse(ok)
        self.assertEqual(len(p.parts["combos"]), G.PART_CAP - 5, "nothing stored")
        self.assertEqual(p.refused, 2)

    def test_a_card_in_neither_list_is_refused(self):
        own, enemy = C.standard_deck("griza"), C.standard_deck("polinore")
        allowed = G.allowed_cards(own, enemy, ("Griza, Lingering Wound", "Ihreniv"))
        p = G.Plan()
        ok, msg = p.write("threats", "Watch Twin Flames on a carrier; hold Somber Surrender.", 1, 1, allowed)
        self.assertTrue(ok, msg)
        ok, msg = p.write("threats", "They may cast Healing Light and Unmake.", 1, 1, allowed)
        self.assertFalse(ok)
        self.assertIn("Healing Light", msg)
        self.assertIn("in neither deck list", msg)
        # relics and terrain belong to no list and may be named; so may both Seekers and Legacies
        ok, msg = p.write("plan", "Take Helm of Wrath; place Starcast Halls; Ihreniv's Last Wail.", 1, 1, allowed)
        self.assertTrue(ok, msg)
        # an unknown list (an imported deck): nothing can be proved, nothing is refused
        ok, _ = p.write("combos", "Healing Light", 1, 1, G.allowed_cards(own, None))
        self.assertTrue(ok)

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
        self.assertIn(sheet, text)
        for ln in text.split("\n"):
            if ln.startswith("  ") and not ln.startswith(("  Griza", "  Ihreniv", "  Polinore", "  Runefold Gauntlet")):
                self.assertLessEqual(len(ln), G.CARD_TEXT_CAP + 12, ln)  # a card line: its whole text is `rules <card>`
        self.assertLess(len(text), 12000)


class TestWiring(unittest.TestCase):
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

    def test_the_start_block_once_and_the_own_list_captured(self):
        c = self.core()
        text = c.wait_for_turn(1.0)
        self.assertEqual(added(text), [G.START_LINE])
        self.assertTrue(text.endswith(G.START_LINE))
        self.assertEqual(c.plan_own, deck30("griza"))
        self.assertEqual(c.adapter.queries, [("deck", {})])
        again = c.state("full")
        self.assertEqual(added(again), [])

    def test_the_first_act_is_stopped_once(self):
        c = self.core()
        c.wait_for_turn(1.0)
        self.assertEqual(c.act(["1"]), G.FIRST_ACT_STOP)
        self.assertEqual(c.adapter.answers, [], "nothing was sent")
        self.assertEqual(c.stats["acts"], 0)
        c.act(["1"])
        self.assertEqual(len(c.adapter.answers), 1, "the second send goes through")
        self.assertTrue(c.summary()["game_plan"]["first_act_stopped"])

    def test_a_bang_goes_through_and_a_written_plan_is_never_stopped(self):
        c = self.core()
        c.wait_for_turn(1.0)
        c.act(["1!"])
        self.assertEqual(len(c.adapter.answers), 1)
        c2 = self.core()
        c2.wait_for_turn(1.0)
        self.assertIn("stored", c2.plan_cmd("write plan Win on relics by round 5"))
        c2.act(["1"])
        self.assertEqual(len(c2.adapter.answers), 1)
        self.assertFalse(c2.summary()["game_plan"]["first_act_stopped"])

    def test_write_amend_read_and_the_record(self):
        c = self.core()
        c.wait_for_turn(1.0)
        self.assertIn("plan: stored", c.plan_cmd("write plan Relics first; deploy Tragedy of Greed early."))
        self.assertIn("refused", c.plan_cmd("write combos Healing Light on Griza").lower())
        self.assertIn("amended", c.plan_cmd("amend plan Their Seeker came out."))
        self.assertTrue(c.plan_cmd("").startswith("YOUR GAME PLAN"))
        self.assertTrue(c.plan_cmd("plan").startswith("PLAN: Relics first"))
        s = c.summary()["game_plan"]
        self.assertEqual(s["written"], True)
        self.assertEqual(s["written_at_decision"], 1)
        self.assertEqual(s["written_at_round"], 1)
        self.assertEqual((s["writes"], s["amends"], s["reads"], s["refused"]), (1, 1, 2, 1))
        self.assertEqual(s["chars"]["plan"], len(c.plan.parts["plan"]))
        rows = [a for k, a in self.trail if k == "plan"]
        self.assertEqual([r["event"] for r in rows], ["write", "write", "amend", "read", "read"])
        self.assertEqual(rows[0]["text"], "Relics first; deploy Tragedy of Greed early.")
        self.assertEqual((rows[0]["round"], rows[0]["decision"], rows[0]["stored"]), (1, 1, True))
        self.assertFalse(rows[1]["stored"])
        self.assertEqual(rows[2]["part"], "plan")

    def test_usage_and_bad_parts(self):
        c = self.core()
        c.wait_for_turn(1.0)
        self.assertIn("plan write <plan|combos|threats> <text>", c.plan_cmd("write stuff here"))
        self.assertIn("plan write <plan|combos|threats> <text>", c.plan_cmd("frobnicate"))
        self.assertIn("no text", c.plan_cmd("write plan"))

    def test_the_material(self):
        c = self.core()
        c.wait_for_turn(1.0)
        text = c.plan_cmd("material")
        self.assertIn("YOUR DECK: Griza, Lingering Wound with Ihreniv; 30 cards (your starting list", text)
        self.assertIn("THE ENEMY'S DECK: Polinore, Prime Archivist with Runefold Gauntlet; its 30-card", text)
        self.assertIn("ITS CARDS BY EFFECT", text)
        self.assertIn("COMBOS: Griza", text)
        self.assertNotIn("`lessons`", text)
        self.assertEqual(c.plan_cmd("material enemy").split("\n")[0][:20], "THE ENEMY'S DECK: Po")
        self.assertEqual(c.summary()["game_plan"]["material_reads"], 2)
        self.assertIn("2x Dilemma of Fate (channel, elite, 3 echo): An opponent chooses an effect for you", text)
        self.assertNotIn("None", text)
        # with the lookups on, `combos` prints the sheet: the material points to it instead of printing it twice
        c.lookups = True
        self.assertEqual(c.plan_cmd("material sheet"), "YOUR SEEKER'S SHEET: `combos` shows it.")

    def test_the_start_line_asks_for_all_three_parts(self):
        self.assertNotIn("\n", G.START_LINE, "one line")
        self.assertIn("all three parts", G.START_LINE)
        for p in G.PARTS:
            self.assertIn(f"`plan write {p} <text>`", G.START_LINE, p)
        self.assertIn("`plan material`", G.START_LINE)
        self.assertLess(len(G.START_LINE), 260)

    def test_the_round_block_shows_the_whole_game_plan(self):
        """Once a round, from the round after the one it was written in, the reply carries the whole stored game plan
        (the `plan` reply's text, its head naming the amend command); not counted as a read; a `shown` trail row."""
        d, v, de = setup_case()
        c = self.core()
        c.wait_for_turn(1.0)
        c.plan_cmd("write plan Relics.")
        c.plan_cmd("write combos Somber Surrender twice.")
        c.plan_cmd("amend threats Their archers.")

        def show(rnd, did):
            v2 = copy.deepcopy(v)
            v2["round"], v2["phase"] = rnd, "action"
            c.adapter.view_data = v2
            dd = dict(d, id=did, round=rnd, type="action_select_unit")
            c.adapter.queue = [dd]
            return c.wait_for_turn(1.0)

        self.assertNotIn("YOUR GAME PLAN", show(1, 2), "round 1 had the start block")
        t = show(2, 3)
        block = c.plan.shown_text()
        self.assertIn(block, t)
        self.assertEqual(t.count("YOUR GAME PLAN"), 1)
        head, *rest = block.split("\n")
        self.assertTrue(head.startswith("YOUR GAME PLAN (first written at decision #1, R1; 1 amend; "), head)
        self.assertTrue(head.endswith("; amend: `plan amend <part> <text>`):"), head)
        self.assertEqual(rest, c.plan.text().split("\n")[1:], "the same text `plan` prints")
        self.assertEqual(rest, ["PLAN: Relics.", "COMBOS: Somber Surrender twice.", "THREATS: [R1] Their archers."])
        self.assertNotIn("YOUR GAME PLAN", show(2, 4), "once a round")
        self.assertNotIn("YOUR GAME PLAN", c.state("full"), "never in another reply")
        c.plan_cmd("amend plan Go for the left relic.")
        t3 = show(3, 5)
        self.assertIn(c.plan.shown_text(), t3)
        self.assertIn("[R2] Go for the left relic.", t3, "the amend lines too")
        s = c.summary()["game_plan"]
        self.assertEqual((s["shown"], s["reads"]), (2, 0), "a showing is not a read")
        rows = [a for k, a in self.trail if k == "plan" and a.get("event") == "shown"]
        self.assertEqual(rows, [{"event": "shown", "round": 2}, {"event": "shown", "round": 3}])

    def test_no_reminder_without_a_plan(self):
        d, v, de = setup_case()
        c = self.core()
        c.wait_for_turn(1.0)
        v2 = copy.deepcopy(v)
        v2["round"], v2["phase"] = 2, "action"
        c.adapter.view_data = v2
        c.adapter.queue = [dict(d, id=7, round=2)]
        self.assertEqual(added(c.wait_for_turn(1.0)), [])

    def test_a_new_game_starts_a_new_plan(self):
        c = self.core()
        c.wait_for_turn(1.0)
        c.plan_cmd("write plan Relics.")
        c._new_game()
        self.assertTrue(c.plan_switch)
        self.assertFalse(c.plan.written())
        self.assertFalse(c.plan_started)

    def test_a_re_pairing_carries_the_plan(self):
        """C2: the re-paired Core USES the carried plan at once: `plan` shows it before its first decision, a write in
        that window is kept, its first decision shows no start block, its first act is not stopped, and the lessons'
        end line said stays said."""
        from session import carry_numbering

        d, v, de = setup_case()
        c = self.core()
        c.adapter.game_id = "g1"
        c.wait_for_turn(1.0)
        self.assertEqual(c.game_seen, "g1")
        c.plan_cmd("write plan Relics.")
        c.lessons_said = True
        new = self.core(queue=[dict(d, id=2)])
        new.adapter.game_id = "g1"
        new.plan_switch = False
        carry_numbering(c, new)
        self.assertTrue(new.plan_switch)
        self.assertTrue(new.lessons_said, "the end line said is carried")
        self.assertEqual(new.plan_cmd("plan"), "PLAN: Relics.", "shown before the new Core's first decision")
        self.assertIn("stored", new.plan_cmd("write combos Somber Surrender twice."))
        self.assertEqual(added(new.wait_for_turn(1.0)), [], "no start block again")
        self.assertEqual(new.plan.parts, {"plan": "Relics.", "combos": "Somber Surrender twice."})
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
        c.plan_cmd("write plan Relics.")
        new = self.core(queue=[dict(d, id=2)])
        new.adapter.game_id = "g2"
        carry_numbering(c, new)
        self.assertEqual(added(new.wait_for_turn(1.0)), [G.START_LINE])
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
    def test_b1_amend_reads_only_its_own_words(self):
        p = G.Plan()
        self.assertTrue(p.write("plan", "Salvage the relic race now.", 1, 1, self.allowed)[0])
        ok, msg = p.amend("plan", "Salvage the relic race now.", 3, 9, self.allowed)
        self.assertTrue(ok, msg)
        # a line stored while the lists were unknown is never re-refused by a later amend
        q = G.Plan()
        self.assertTrue(q.write("threats", "they hold Healing Light", 1, 1, None)[0])
        ok, msg = q.amend("threats", "Their Seeker came out.", 2, 5, self.allowed)
        self.assertTrue(ok, msg)
        # the agent's own words are still read
        ok, msg = q.amend("threats", "they hold Healing Light", 2, 6, self.allowed)
        self.assertFalse(ok, msg)

    def test_b1_amend_with_a_common_word_card_through_the_core(self):
        c = self.core()
        c.wait_for_turn(1.0)
        self.assertIn("stored", c.plan_cmd("write plan Relics first."))
        self.assertIn("amended", c.plan_cmd("amend plan Salvage the relic race now."))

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
        p = G.Plan()
        self.assertTrue(p.write("plan", text, 1, 1, self.allowed)[0])

    def test_b4_the_refusal_says_how_to_pass_and_lower_case_passes(self):
        p = G.Plan()
        ok, msg = p.write("plan", "Keep a Second Wind of units back.", 1, 1, self.allowed)
        self.assertFalse(ok)
        self.assertIn("Second Wind is a card in neither deck list", msg)
        self.assertIn("if you mean the words, write them in lower case", msg)
        self.assertTrue(p.write("plan", "Keep a second wind of units back.", 1, 1, self.allowed)[0])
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
                self.assertIn("stored", blue.plan_cmd("write combos Healing Light first."))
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
                self.assertIn("in neither deck list", blue.plan_cmd("write combos Healing Light first."))
                self.assertEqual(blue.plan.summary()["material_reads"], 1, "the early call was not counted")
            finally:
                game.stop()

    def test_c1_a_write_before_the_first_decision_caches_nothing(self):
        """The enemy's list answers before the seat's first decision while its own list is not known yet: nothing is
        cached, so the first decision's own list is used afterwards (material and refusals)."""
        c = self.core()
        self.assertIn("stored", c.plan_cmd("write combos Healing Light first."))
        self.assertIsNone(c._plan_lists_cache)
        c.wait_for_turn(1.0)
        self.assertIn("30 cards (your starting list)", c.plan_cmd("material mine"))
        self.assertIn("in neither deck list", c.plan_cmd("write combos Healing Light first."))

    def test_c3_a_core_made_mid_game_never_stops_and_says_one_line(self):
        d, v, de = setup_case()
        v["round"], v["phase"] = 4, "action"
        q = [dict(d, id=40, round=4, type="action_select_unit"), dict(d, id=41, round=4, type="action_select_unit")]
        c = self.core(view=v, queue=q)
        self.assertEqual(added(c.wait_for_turn(1.0)), [G.LATE_LINE])
        self.assertNotIn("!", G.LATE_LINE)
        c.act(["1"])
        self.assertEqual(len(c.adapter.answers), 1, "no first-act stop in round 4")
        self.assertEqual(added(c.wait_for_turn(1.0)), [], "once")
        c2 = self.core(view=v, queue=[dict(d, id=40, round=4, type="action_select_unit")])
        c2.plan.write("plan", "Relics.", 4, 1, None)
        self.assertEqual(added(c2.wait_for_turn(1.0)), [], "no line once a plan is written")

    def test_c4_the_stop_suggests_no_bang_and_a_forced_dict_step_goes_through(self):
        self.assertNotIn("!", G.FIRST_ACT_STOP)
        self.assertIn("send the act again to act without one", G.FIRST_ACT_STOP)
        c = self.core()
        c.wait_for_turn(1.0)
        c.act([{"answer": "1", "force": True}])
        self.assertFalse(c.plan_first_stop, "a dict step with force: true is a forced step")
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

    def test_c6_a_plan_written_mid_round_is_first_reminded_next_round(self):
        d, v, de = setup_case()
        c = self.core()
        c.wait_for_turn(1.0)

        def show(rnd, did):
            v2 = copy.deepcopy(v)
            v2["round"], v2["phase"] = rnd, "action"
            c.adapter.view_data = v2
            c.adapter.queue = [dict(d, id=did, round=rnd, type="action_select_unit")]
            return c.wait_for_turn(1.0)

        self.assertNotIn("YOUR GAME PLAN", show(3, 2))
        c.act(["1!"])
        self.assertIn("stored", c.plan_cmd("write plan Relics."))
        self.assertNotIn("YOUR GAME PLAN", show(3, 3), "not in the round it was first written")
        self.assertIn(c.plan.shown_text(), show(4, 4))

    # ------------------------------------------------------------------ D: the text shown
    def test_d1_new_text_says_game_plan(self):
        """The command is `plan`; the feature is "game plan" in every new text (an act's steps are "a plan")."""
        p = G.Plan()
        p.write("plan", "Relics.", 1, 1, None)
        for t in (
            G.START_LINE,
            p.shown_text(),
            G.FIRST_ACT_STOP,
            G.LATE_LINE,
            G.empty_text(),
            G.help_text(True, False),
        ):
            body = t[len(G.START_PREFIX) :] if t.startswith(G.START_PREFIX) else t
            self.assertIn("game plan", body.lower(), t)
        self.assertIn("game plan", self._mcp_plan_description())

    def _mcp_plan_description(self):
        import mcp_server

        return mcp_server.PLAN_TOOL["description"]

    def test_d2_our_sheet_fields_are_named_without_advice(self):
        for t in (G.help_text(True, False), G.empty_text()):
            self.assertIn(G.SHEET_SHAPES, t)
        for f in ("How it wins", "Do, Needs, Fails", "Watch", "effect class", "nothing is checked"):
            self.assertIn(f, G.SHEET_SHAPES)
        clean_env()
        self.assertNotIn(G.SHEET_SHAPES, C.handbook_text("griza"))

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
        self.assertLess(len(G.empty_text()), 400)

    def test_d6_the_handbook_sections(self):
        hb = C.handbook_text("griza")
        self.assertNotIn("\n\n\n## Your game plan", hb)
        self.assertNotIn("## Lessons", hb)
        os.environ["AGENT_BRIDGE_LESSONS"] = "1"
        both = C.handbook_text("griza")
        self.assertIn("\n\n## Your game plan\n", both)
        self.assertIn("\n\n## Lessons from earlier games\n", both)
        os.environ.pop("AGENT_BRIDGE_GAME_PLAN")
        only = C.handbook_text("griza")
        self.assertNotIn("## Your game plan", only)
        self.assertIn("\n\n## Lessons from earlier games\n", only)
        self.assertNotIn("\n\n\n", only[-600:])

    def test_d7_and_m30_event_rows_have_their_own_field(self):
        c = self.core()
        c.wait_for_turn(1.0)
        self.assertEqual(c.act(["1"]), G.FIRST_ACT_STOP)
        c.plan_cmd("write plan Relics.")
        c.plan_cmd("amend plan More.")
        c.plan_cmd("")
        c.plan_cmd("material mine")
        events = [a.get("event") for k, a in self.trail if k == "plan"]
        self.assertEqual(events, ["first_act_stop", "write", "amend", "read", "material"])
        self.assertTrue(all("op" not in a for k, a in self.trail if k == "plan"))
        stop = next(a for k, a in self.trail if a.get("event") == "first_act_stop")
        self.assertEqual((stop["round"], stop["decision"]), (1, 1))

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
                self.assertIn(G.START_LINE, first)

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
        text = "Relics first; hold the centre; deploy the fliers late. " * 10  # 550 characters
        with mock.patch.dict(os.environ, {}):
            clean_env()
            seq = max(rf.load()["sequences"], key=lambda s: len(s["steps"]))
            gold = rf.load_golden()["seq:" + f"{seq['game']}-{seq['seat']}"]
            os.environ["AGENT_BRIDGE_GAME_PLAN"] = "1"
            core = rf.new_core(seq["seat"], seq.get("two_seat", True))
            core.plan.write("plan", text, 1, 1, None)
            out = []
            for st in seq["steps"]:
                core.adapter.put(st["decision"], st["view"])
                out.append(core.wait_for_turn(1.0))
        extra = sum(len(t) - len(g) for t, g in zip(out, gold, strict=True))
        rounds = {st["view"].get("round") for st in seq["steps"]} - {None}
        block = core.plan.shown_text()
        self.assertEqual(extra, len(G.START_LINE) + 1 + (len(rounds) - 1) * (len(block) + 1))
        self.assertEqual(core.plan.summary()["shown"], len(rounds) - 1)
        self.assertLess(len(block), len(text) + 250, "the game plan's own length and a head")

    def test_the_round_block_at_the_caps(self):
        p = G.Plan()
        for part in G.PARTS:
            self.assertTrue(p.write(part, "x" * G.PART_CAP, 1, 1, None)[0])
        n = len(p.shown_text())
        self.assertGreater(n, 3 * G.PART_CAP)
        self.assertLess(n, 6200, "at most about 6,000 characters a round")


if __name__ == "__main__":
    unittest.main()
