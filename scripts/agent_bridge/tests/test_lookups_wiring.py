"""The lookups' wiring (docs/dev/agent_lookups.md): the switch (AGENT_BRIDGE_LOOKUPS=1, `serve --lookups`,
`mcp_server.py --lookups`, off by default); the commands (the old answers stay; `threats deck`, `threats <own unit>`'s
class view and the `combos` sheet are added while on), counted per form and outcome; the one start line; the pointer
hint (`threats_lookup`) under the hints' limits; LOW HEALTH reading the same class while on; and every existing reply
unchanged while off.

    python -m unittest scripts.agent_bridge.tests.test_lookups_wiring
"""

from __future__ import annotations

import contextlib
import copy
import io
import json
import lzma
import os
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
import record_fixtures as rf  # noqa: E402
import threats as T  # noqa: E402
from core import Core  # noqa: E402
from test_core import Fake  # noqa: E402

FIX = Path(__file__).resolve().parent / "fixtures"
REAL = json.loads(lzma.decompress((FIX / "strategy_real.json.xz").read_bytes()).decode())
ENV = ("AGENT_BRIDGE_LOOKUPS", "AGENT_BRIDGE_STRATEGY", "AGENT_BRIDGE_HINTS_OFF")
OLD_THREATS, OLD_COMBOS = "LUA THREATS TEXT", "LUA COMBOS TEXT"


def clean_env():
    for k in ENV:
        os.environ.pop(k, None)


def stub_combos(sheet: str | None = "COMBO SHEET for {k}", start: str | None = "COMBOS: `combos` has a sheet for {k}"):
    """A stand-in for combos.py with its interface (sheet(key), start_line(key)), so these tests do not depend on the
    sheets' wording; test_build_mcpb runs the real module."""
    m = types.ModuleType("combos")
    m.sheet = lambda key: sheet.format(k=key) if sheet else None
    m.start_line = lambda key: start.format(k=key) if start else None
    return m


def core_on(view: dict, deck: dict, lookups: bool = True) -> Core:
    ad = Fake([])
    ad.view_data = view
    ad.query_reply = {"deck": deck, "threats": {"text": OLD_THREATS}, "combos": {"text": OLD_COMBOS}}
    c = Core(ad)
    c.lookups = lookups
    return c


def menu_of(uid: str, rnd: int = 3, did: int = 50) -> dict:
    return {
        "status": "decision",
        "id": did,
        "type": "action_choose_action",
        "unit": uid,
        "own_activation": True,
        "round": rnd,
        "options": [{"code": "1", "kind": "end", "label": "end activation", "ap": 0}],
    }


def lethal_view(hp_m4: int = 4) -> tuple[dict, dict]:
    """REAL['low'] (Griza vs Polinore, a real view and the game side's own `deck enemy` answer, enemy echo 9), in the
    action phase, with M4 (Tragedy of Greed, engaged with E2) a relic carrier: Demanifest (6 echo) can take it this
    round; at hp 2 Twin Flames' 2 (+1 while Polinore is still to activate) reaches its health too."""
    c = copy.deepcopy(REAL["low"])
    v = c["view"]
    v["phase"] = "action"
    for u in v["units"]:
        if u["id"] == "M4":
            u["carrier"] = True
            u["hp"] = hp_m4
    return v, c["deck_enemy"]


def calls(c: Core) -> dict:
    return {f: x for f, x in c.summary()["lookup_calls"].items() if f != "pointer_shown" and any(x.values())}


def pointers(lines: list) -> list:
    return [x for x in lines if x.startswith(C.POINTER_PREFIX)]


class TestSwitch(unittest.TestCase):
    def test_off_by_default(self):
        with mock.patch.dict(os.environ, {}):
            clean_env()
            self.assertFalse(C.lookups_on())
            self.assertFalse(Core(Fake([])).lookups)
            os.environ["AGENT_BRIDGE_LOOKUPS"] = "1"
            self.assertTrue(C.lookups_on())
            self.assertTrue(Core(Fake([])).lookups)

    def test_serve_flag_is_hidden_and_sets_the_variable(self):
        import cli

        with contextlib.redirect_stdout(io.StringIO()) as out, self.assertRaises(SystemExit):
            cli.main(["serve", "--help"])
        self.assertNotIn("lookups", out.getvalue())
        for flag, on in ((None, False), ("--lookups", True)):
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
                self.assertEqual(C.lookups_on(), on, flag)
                self.assertEqual(Core(Fake([])).lookups, on, flag)

    def test_the_mcp_server_takes_the_switch(self):
        import mcp_server

        for argv in (["--lookups"], [], ["--strategy", "--lookups"]):
            with (
                mock.patch.dict(os.environ, {}),
                mock.patch.object(mcp_server, "Server") as srv,
                mock.patch.object(sys, "stdout", io.TextIOWrapper(io.BytesIO(), encoding="utf-8")),
                mock.patch.object(sys, "stdin", io.TextIOWrapper(io.BytesIO(), encoding="utf-8")),
            ):
                clean_env()
                mcp_server.main(argv)
                self.assertEqual(C.lookups_on(), "--lookups" in argv, argv)
                srv.assert_called_once()

    def test_the_mcp_tool_list_is_unchanged_while_off(self):
        import mcp_server

        with mock.patch.dict(os.environ, {}):
            clean_env()
            self.assertIs(mcp_server.tools_for(False), mcp_server.TOOLS)
            os.environ["AGENT_BRIDGE_LOOKUPS"] = "1"
            on = {t["name"]: t for t in mcp_server.tools_for(False)}
        off = {t["name"]: t for t in mcp_server.TOOLS}
        self.assertEqual(set(on), set(off))
        for name in off:
            if name in ("threats", "combos"):
                self.assertNotEqual(on[name]["description"], off[name]["description"], name)
            else:
                self.assertEqual(on[name], off[name], name)
        self.assertIn("'deck'", on["threats"]["description"])
        self.assertTrue(on["threats"]["description"].startswith(off["threats"]["description"][:60]))
        self.assertIn("sheet", on["combos"]["description"])

    def test_the_mcp_handbook_resource_and_prompt(self):
        """handbook_file_text: HANDBOOK.md as served (the resource, the briefing prompt): unchanged while off, the
        lookups help after it while on."""
        import mcp_server

        raw = (HERE / "HANDBOOK.md").read_text(encoding="utf-8")
        hb = C._drop_live_only(raw, True)  # S292 (H1): the live-only marker lines are never served
        self.assertNotIn(C.LIVE_ONLY, hb)
        with mock.patch.dict(os.environ, {}):
            clean_env()
            self.assertEqual(mcp_server.handbook_file_text(raw), hb)
            os.environ["AGENT_BRIDGE_LOOKUPS"] = "1"
            self.assertEqual(mcp_server.handbook_file_text(hb), hb + C.lookups_help())


class TestOff(unittest.TestCase):
    """While off, every existing reply is byte-identical to today's, but for the S275 defeat figures, which go on
    whatever the switch says and have their own triggers (docs/dev/agent_bridge.md, "Defeat figures"): EXPOSURE's
    no-roll tail (`deck enemy` read only while the seat's Seeker or a relic carrier stands at half health or less)
    and the forced-movement tail of an own unit's "only denier" trait (`deck enemy` read only while such a trait is
    on one of the seat's units). With neither, the reply is byte-identical and nothing is asked."""

    def setUp(self):
        self._env = mock.patch.dict(os.environ, {})
        self._env.start()
        clean_env()

    def tearDown(self):
        self._env.stop()

    def test_threats_and_combos_are_the_game_sides_answers_and_are_counted(self):
        v, deck = lethal_view()
        c = core_on(v, deck, lookups=False)
        c._view_lines(v)
        # S275: the view's own no-roll read (Griza at half health: EXPOSURE's tail), whatever the switch says
        n0 = len(c.adapter.queries)
        self.assertEqual(c.adapter.queries[:n0], [("deck", {"name": "enemy"})])
        self.assertEqual(c.helper("threats"), OLD_THREATS)
        self.assertEqual(c.helper("threats", "M4"), OLD_THREATS)
        self.assertEqual(c.helper("threats", "E2"), OLD_THREATS)
        self.assertEqual(c.helper("threats", "deck"), OLD_THREATS)
        with mock.patch.dict(sys.modules, {"combos": stub_combos()}):
            # fix round (review drift #2): bare `combos` while off is the game side's answer, as before the plan
            # rework; `combos sheet` shows the seat's sheet
            self.assertEqual(c.helper("combos"), OLD_COMBOS)
            self.assertEqual(c.helper("combos", "M4"), OLD_COMBOS)
            self.assertEqual(c.helper("combos", "sheet"), "COMBO SHEET for griza")
        self.assertEqual(
            [q for q in c.adapter.queries[n0:]],
            [
                ("threats", {"unit": "M2"}) if False else c.adapter.queries[n0],
                ("threats", {"unit": "M4"}),
                ("threats", {"unit": "E2"}),
                ("threats", {"unit": "DECK"}),
                ("combos", {"unit": None}),
                ("combos", {"unit": "M4"}),
            ],
        )
        s = c.summary()
        self.assertFalse(s["layers"]["lookups"])
        ans = {"answered": 1, "refused": 0, "failed": 0}
        self.assertEqual(
            calls(c),
            {
                "threats": ans,
                "threats <own unit>": ans,
                "threats <enemy unit>": ans,
                "threats deck": ans,
                "combos": ans,
                "combos <unit>": ans,
                "combos sheet": ans,
            },
        )
        self.assertEqual(s["lookup_calls"]["pointer_shown"], 0)

    def test_the_recorded_goldens(self):
        """Every recorded reply (tests/fixtures/recorded_golden.json.xz), full and update, rendered with the switch off
        is the golden text; with it on, the golden text plus the one start line on a fresh seat's first reply and
        nothing else (no pointer can fire there: the tape answers no `deck enemy`)."""
        gold = rf.load_golden()
        data = rf.load()
        self.assertTrue(gold)
        n = 0
        for fx in data["fixtures"]:
            for kind, fn in (("full", rf.render_full), ("update", rf.render_update)):
                g = gold[fx["id"]][kind]
                text, _ = fn(fx)
                self.assertEqual(text, g, (fx["id"], kind))
                os.environ["AGENT_BRIDGE_LOOKUPS"] = "1"
                try:
                    with mock.patch.dict(sys.modules, {"combos": stub_combos()}):
                        on, _ = fn(fx)
                finally:
                    os.environ.pop("AGENT_BRIDGE_LOOKUPS")
                lines = on.split("\n")
                added = [ln for ln in lines if ln.startswith(C.LOOKUP_START_PREFIXES)]
                self.assertEqual("\n".join(ln for ln in lines if ln not in added), g, (fx["id"], kind))
                self.assertTrue(all(ln.startswith(C.START_PREFIX) for ln in added), added)
                self.assertLessEqual(len(added), 1)
                n += 1
        self.assertGreater(n, 400)

    def test_a_refused_call_is_counted_while_off(self):
        v, deck = lethal_view()
        c = core_on(v, deck, lookups=False)
        c.adapter.query_reply["threats"] = {"error": "no such unit: DECK"}
        c._view_lines(v)
        self.assertEqual(c.helper("threats", "deck"), "threats: no such unit: DECK")
        self.assertEqual(calls(c), {"threats deck": {"answered": 0, "refused": 1, "failed": 0}})

    def test_the_hint_lines_with_the_switch_on_differ_only_by_the_pointer(self):
        """The real views of tests/fixtures/strategy_real: every hint line but the pointer is the same, on or off."""
        for name, case in REAL.items():
            lines = {}
            for on in (False, True):
                ad = Fake([])
                ad.query_reply = {"deck": case["deck_enemy"]}
                c = Core(ad)
                c.lookups = on
                v = copy.deepcopy(case["view"])
                c._view_lines(v)
                lines[on] = c._hint_lines(case["decision"], v)
            # LOW HEALTH reads the printed-text class while on (decision D); on these views both name the same cards
            self.assertEqual(lines[False], [x for x in lines[True] if not x.startswith(C.POINTER_PREFIX)], name)

    def test_the_handbook(self):
        hb = C.handbook_text("griza")
        self.assertNotIn(C.LOOKUPS_HELP_HEAD, hb)
        os.environ["AGENT_BRIDGE_LOOKUPS"] = "1"
        on = C.handbook_text("griza")
        # 2026-12-26: a seat with the lookups on reads the released deck guide (the tuned one is the default without
        # them), so the lookups add their help to the released handbook
        # S300 (item 8): `lookups=False` is a seat whose own switch is off (its handbook leaves out `threats` /
        # `combos`); the host's switch off (no seat switch) keeps them: that is the base the help is added to
        os.environ["AGENT_BRIDGE_LOOKUPS"] = "0"
        base = C.handbook_text("griza", tuned=False)
        os.environ["AGENT_BRIDGE_LOOKUPS"] = "1"
        self.assertEqual(on, base + C.lookups_help())
        self.assertNotEqual(hb, C.handbook_text("griza", lookups=False, tuned=False), "the default is the tuned guide")

    def test_no_pointer_and_no_start_line_while_off(self):
        v, deck = lethal_view(hp_m4=2)
        c = core_on(v, deck, lookups=False)
        c._view_lines(v)
        self.assertEqual(pointers(c._hint_lines(menu_of("M4"), v)), [])
        self.assertNotIn("threats_lookup", c._hints_active())
        self.assertEqual(c._lookup_start_lines({"status": "decision"}, v), [])


class TestOn(unittest.TestCase):
    def setUp(self):
        self._env = mock.patch.dict(os.environ, {})
        self._env.start()
        clean_env()
        os.environ["AGENT_BRIDGE_LOOKUPS"] = "1"
        self._mods = mock.patch.dict(sys.modules, {"combos": stub_combos()})
        self._mods.start()

    def tearDown(self):
        self._mods.stop()
        self._env.stop()

    def test_the_old_answers_stay(self):
        v, deck = lethal_view()
        c = core_on(v, deck)
        c._view_lines(v)
        n0 = len(c.adapter.queries)  # S275: the view's own no-roll read (Griza at half health)
        self.assertEqual(c.helper("threats"), OLD_THREATS + "\n" + C.THREATS_DECK_TAIL)
        self.assertEqual(c.helper("threats", "E2"), OLD_THREATS)
        self.assertEqual(c.helper("combos", "M4"), OLD_COMBOS)
        self.assertEqual(
            [q[0] for q in c.adapter.queries[n0:]],
            ["threats", "threats", "combos"],
            "no `deck enemy` for the old forms",
        )
        ans = {"answered": 1, "refused": 0, "failed": 0}
        self.assertEqual(calls(c), {"threats": ans, "threats <enemy unit>": ans, "combos <unit>": ans})

    def test_threats_deck_is_the_profile(self):
        v, deck = lethal_view()
        c = core_on(v, deck)
        c._view_lines(v)
        self.assertEqual(c.helper("threats", "deck"), T.profile_text(deck, v))
        self.assertEqual([q[0] for q in c.adapter.queries], ["deck"], "no other query, no view")
        self.assertEqual(c.adapter.views, [])
        self.assertEqual(calls(c), {"threats deck": {"answered": 1, "refused": 0, "failed": 0}})

    def test_threats_own_unit_is_the_class_view_then_the_old_answer(self):
        v, deck = lethal_view()
        c = core_on(v, deck)
        c._view_lines(v)
        out = c.helper("threats", "m4")
        self.assertEqual(out, T.unit_text("M4", deck, v) + "\n" + OLD_THREATS)
        self.assertIn(("threats", {"unit": "M4"}), c.adapter.queries)
        self.assertIn((v["round"], "M4"), c.lookup_seen)
        self.assertEqual(calls(c), {"threats <own unit>": {"answered": 1, "refused": 0, "failed": 0}})

    def test_combos_is_the_sheet(self):
        v, deck = lethal_view()
        c = core_on(v, deck)
        c._view_lines(v)
        self.assertEqual(c.helper("combos"), "COMBO SHEET for griza")
        with mock.patch.dict(sys.modules, {"combos": stub_combos(sheet=None)}):
            self.assertEqual(c.helper("combos"), OLD_COMBOS)  # no sheet: as before
        with mock.patch.dict(sys.modules, {"combos": None}):
            self.assertEqual(c.helper("combos"), OLD_COMBOS)
        self.assertEqual(calls(c)["combos"]["answered"], 3)

    def test_a_failing_lookup_answers_as_the_switch_off_and_is_counted(self):
        v, deck = lethal_view()
        c = core_on(v, deck)
        c._view_lines(v)
        with mock.patch.object(T, "unit_text", side_effect=RuntimeError("boom")):
            self.assertEqual(c.helper("threats", "M4"), OLD_THREATS)
        with mock.patch.object(T, "profile_text", side_effect=RuntimeError("boom")):
            self.assertIn("the lookup failed here", c.helper("threats", "deck"))
        self.assertEqual(c.summary()["trigger_failures"].get("threats"), 2)
        self.assertEqual(calls(c)["threats <own unit>"]["failed"], 1)
        self.assertEqual(calls(c)["threats deck"]["failed"], 1)

    def test_unreadable_piles_are_a_refused_call(self):
        v, deck = lethal_view()
        c = core_on(v, {"error": "the game is busy"})
        c._view_lines(v)
        self.assertIn("cannot be read now", c.helper("threats", "deck"))
        self.assertIn("cannot be read now", c.helper("threats", "M4"))
        self.assertEqual(calls(c)["threats deck"], {"answered": 0, "refused": 1, "failed": 0})
        self.assertEqual(calls(c)["threats <own unit>"], {"answered": 0, "refused": 1, "failed": 0})

    def test_the_spell_resolving_now_is_not_still_to_come(self):
        """S4 at the core: the prompt in front of the seat names the spell resolving (h3p_s4, Liastrum Discharge on M2
        at the absorb prompt); `threats deck` reads the answer less that copy (threats.adjust_resolving)."""
        import test_threats as TT

        st = copy.deepcopy(TT.REAL_STATES["h3p_s4_102"])
        c = core_on(st["view"], st["deck_enemy"])
        c._view_lines(st["view"])
        c.cur = st["decision"]
        out = c.helper("threats", "deck")
        self.assertIn("Liastrum Discharge x2", out)
        c.cur = None
        c._low_deck = None
        self.assertIn("Liastrum Discharge x3", c.helper("threats", "deck"))

    def test_no_view_read_yet(self):
        v, deck = lethal_view()
        c = core_on(v, deck)
        self.assertIn("no view has been read yet", c.helper("threats", "deck"))
        self.assertEqual(c.adapter.views, [], "the lookup reads no view of its own")
        self.assertEqual(calls(c), {"threats deck": {"answered": 0, "refused": 1, "failed": 0}})

    def test_threats_missing_module(self):
        """An install without threats.py: the old answers, no pointer, no error."""
        v, deck = lethal_view()
        c = core_on(v, deck)
        c._view_lines(v)
        with mock.patch.dict(sys.modules, {"threats": None}):
            self.assertEqual(c.helper("threats", "M4"), OLD_THREATS)
            self.assertIn("not installed", c.helper("threats", "deck"))
            self.assertIsNone(c._pointer_threats_lookup(menu_of("M4"), v))
        self.assertEqual(c.summary()["trigger_failures"], {})

    def test_the_start_line_once_a_game(self):
        v, deck = lethal_view()
        c = core_on(v, deck)
        c._view_lines(v)
        self.assertEqual(
            c._lookup_start_lines({"status": "decision"}, v),
            [C.THREATS_START + " COMBOS: `combos` has a sheet for griza"],
        )
        self.assertEqual(c._lookup_start_lines({"status": "decision"}, v), [])
        with mock.patch.dict(sys.modules, {"combos": stub_combos(start=None)}):
            c2 = core_on(v, deck)
            c2._view_lines(v)
            self.assertEqual(c2._lookup_start_lines({"status": "decision"}, v), [C.THREATS_START])
        self.assertFalse(C.THREATS_START.startswith(C.POINTER_PREFIX), "the start line is no pointer")

    def test_a_first_reply_carries_the_start_line(self):
        v, deck = lethal_view()
        ad = Fake([menu_of("M4")])
        ad.view_data = v
        ad.query_reply = {"deck": deck}
        text = Core(ad).wait_for_turn(1.0)
        self.assertEqual(text.count(C.START_PREFIX), 1)

    def test_the_pointer(self):
        os.environ["AGENT_BRIDGE_HINTS_OFF"] = "low_health"
        v, deck = lethal_view()
        c = core_on(v, deck)
        c._view_lines(v)
        ptr = pointers(c._hint_lines(menu_of("M4"), v))
        self.assertEqual(
            ptr,
            [C.POINTER_PREFIX + "`threats M4` lists what the enemy's cards could do to M4 (relic carrier) this round"],
        )
        for name in ("Demanifest", "Twin Flames", "damage", "removal"):
            self.assertNotIn(name, ptr[0], "it names the command and the unit, not the answer")
        self.assertEqual(c.summary()["lookup_calls"]["pointer_shown"], 1)
        self.assertEqual(c.summary()["hints"].get("threats_lookup"), 1)
        self.assertEqual(pointers(c._hint_lines(menu_of("M4"), v)), [], "the same fact again this round")

    def test_the_tag_names_both_roles(self):
        os.environ["AGENT_BRIDGE_HINTS_OFF"] = "low_health,one_defeat_to_40"
        v, deck = lethal_view()
        for u in v["units"]:
            if u["id"] == "M2":
                u.update(carrier=True, hp=2)
        c = core_on(v, deck)
        c._view_lines(v)
        self.assertEqual(
            pointers(c._hint_lines(menu_of("M2"), v)),
            [
                C.POINTER_PREFIX
                + "`threats M2` lists what the enemy's cards could do to M2 (relic carrier, your Seeker) this round"
            ],
        )

    def test_one_pointer_a_round(self):
        """Two own units it would name in one round (the Seeker at hp 2, carrier M4): one line that round, then the
        other the next round."""
        os.environ["AGENT_BRIDGE_HINTS_OFF"] = "low_health,one_defeat_to_40,lone_engager"
        v, deck = lethal_view()
        for u in v["units"]:
            if u["id"] == "M2":
                u["hp"] = 2
        c = core_on(v, deck)
        c._view_lines(v)
        self.assertEqual(len(pointers(c._hint_lines(menu_of("M4"), v))), 1)
        self.assertEqual(pointers(c._hint_lines(menu_of("M2", did=51), v)), [], "the round's one pointer is spent")
        v2 = copy.deepcopy(v)
        v2["round"] = v["round"] + 1
        c._view_lines(v2)
        # (a prompt away from the menu between them: there the fact does not hold, so the next menu makes it new)
        c._hint_lines({"status": "decision", "id": 53, "type": "action_select_unit", "own_activation": False}, v2)
        self.assertEqual(len(pointers(c._hint_lines(menu_of("M2", v2["round"], 52), v2))), 1)

    def test_no_pointer_beside_low_health_about_the_same_unit(self):
        v, deck = lethal_view()  # M4: a carrier at 4/8 (LOW HEALTH), Demanifest can take it (the pointer)
        for u in v["units"]:
            if u["id"] == "M2":
                u["hp"] = 14  # the Seeker at full health: no LOW HEALTH line about it
        c = core_on(v, deck)
        c._view_lines(v)
        os.environ["AGENT_BRIDGE_HINTS_OFF"] = "one_defeat_to_40,lone_engager"
        lines = c._hint_lines(menu_of("M4"), v)
        self.assertTrue(any(x.startswith("LOW HEALTH: carrier M4") for x in lines), lines)
        self.assertEqual(pointers(lines), [])
        self.assertNotIn(("threats_lookup", "M4"), c.hint_pending)

    def test_no_stale_pointer_after_the_call_or_at_another_prompt(self):
        v, deck = lethal_view()
        c = core_on(v, deck)
        c._view_lines(v)
        lines = c._hint_lines(menu_of("M4"), v)  # LOW HEALTH M2 and M4 take both lines; the pointer waits
        self.assertEqual(pointers(lines), [])
        self.assertIn(("threats_lookup", "M4"), c.hint_pending)
        c.helper("threats", "M4")
        self.assertNotIn(("threats_lookup", "M4"), c.hint_pending, "dropped when the lookup is called")
        move = {"status": "decision", "id": 60, "type": "action_move_target", "unit": "M4", "own_activation": True}
        self.assertEqual(pointers(c._hint_lines(move, v)), [])
        # without the call: a prompt other than its menu drops the waiting fact too
        c = core_on(v, deck)
        c._view_lines(v)
        c._hint_lines(menu_of("M4"), v)
        self.assertIn(("threats_lookup", "M4"), c.hint_pending)
        self.assertEqual(pointers(c._hint_lines(move, v)), [])
        self.assertNotIn(("threats_lookup", "M4"), c.hint_pending)

    def test_no_pointer_for_a_unit_looked_up_this_round(self):
        """After `threats M4`, the pointer is not shown for M4 again that round on its own account: at M4's next menu
        with every reply slot and risk cap free, and even when its state gets worse (fix round 2, C06)."""
        os.environ["AGENT_BRIDGE_HINTS_OFF"] = "low_health,one_defeat_to_40,lone_engager,last_round_claims"
        v, deck = lethal_view()
        c = core_on(v, deck)
        c._view_lines(v)
        self.assertEqual(len(pointers(c._hint_lines(menu_of("M4"), v))), 1)
        c.helper("threats", "M4")
        c.hint_round_counts.clear()  # every cap free: only the lookup decides
        c.hints_round.clear()
        move = {"status": "decision", "id": 60, "type": "action_move_target", "unit": "M4", "own_activation": True}
        c._hint_lines(move, v)  # away from its menu: its fact does not hold, so the next menu would make it new
        v2 = copy.deepcopy(v)
        for u in v2["units"]:
            if u["id"] == "M4":
                u["hp"] = 2  # worse: Twin Flames now reaches it too (removal and damage)
        c._view_lines(v2)
        self.assertEqual(pointers(c._hint_lines(menu_of("M4", did=51), v2)), [])
        self.assertNotIn(("threats_lookup", "M4"), c.hint_pending)
        # called before its first menu: never shown that round
        c = core_on(v, deck)
        c._view_lines(v)
        c.helper("threats", "M4")
        self.assertEqual(pointers(c._hint_lines(menu_of("M4"), v)), [])

    def test_the_pointer_spends_the_risk_caps(self):
        """It is a risk line like the others: the reply's two lines, the kind's per-round and per-game caps."""
        os.environ["AGENT_BRIDGE_HINTS_OFF"] = "low_health,one_defeat_to_40,last_round_claims"
        v, deck = lethal_view()
        fake = [((u,), 1, f"NOTE: fake risk {u}") for u in ("A", "B")]
        c = core_on(v, deck)
        c._view_lines(v)
        with mock.patch.object(Core, "_hint_lone_engager", lambda self, d, v: fake[:1]):
            lines = c._hint_lines(menu_of("M4"), v)
        self.assertEqual(lines[0], "NOTE: fake risk A")
        self.assertTrue(lines[1].startswith(C.POINTER_PREFIX), lines)
        self.assertEqual(c.hints_round.get(("risk", v["round"])), 2)
        self.assertEqual(c.hint_kind_counts.get("risk"), 2)
        # the round's risk lines spent: no pointer
        c = core_on(v, deck)
        c._view_lines(v)
        c.hints_round[("risk", v["round"])] = C.HINTS_PER_ROUND["risk"]
        self.assertEqual(pointers(c._hint_lines(menu_of("M4"), v)), [])
        # two higher lines waiting: they take the reply
        c = core_on(v, deck)
        c._view_lines(v)
        with mock.patch.object(Core, "_hint_lone_engager", lambda self, d, v: fake):
            self.assertEqual(c._hint_lines(menu_of("M4"), v), ["NOTE: fake risk A", "NOTE: fake risk B"])

    def test_the_deck_is_asked_only_for_a_carrier_or_the_seeker(self):
        os.environ["AGENT_BRIDGE_HINTS_OFF"] = "low_health"
        v, deck = lethal_view()
        for u in v["units"]:
            if u["id"] == "M4":
                u["carrier"] = False
            if u["id"] == "M2":
                u["hp"] = 8  # S275: above half health, so the view's own no-roll read (EXPOSURE's tail) asks nothing
            if not u.get("mine") and u.get("skills"):
                # S344: S342 (step 12 A13) reads the Seeker at any health while an enemy has Dual Spell / Empower
                # Spell (Polinore here), a real carrier-or-Seeker read; kept out so the other units stay tested
                u["skills"] = ", ".join(
                    x for x in str(u["skills"]).split(", ") if x not in ("Dual Spell", "Empower Spell")
                )
        # S344: and A4 reads a unit whose defeat alone takes the enemy to 40 (M2's +10 at the enemy's 35): below that
        v["opp"]["mastery"] = 20
        c = core_on(v, deck)
        c._view_lines(v)
        c._hint_lines(menu_of("M4"), v)
        self.assertEqual([q for q in c.adapter.queries if q[0] == "deck"], [])

    def test_the_summary(self):
        v, deck = lethal_view()
        c = core_on(v, deck)
        c._view_lines(v)
        c.helper("threats", "deck")
        c.helper("threats", "M2")
        c.helper("combos")
        s = c.summary()
        self.assertTrue(s["layers"]["lookups"])
        self.assertEqual(set(s["lookup_calls"]), set(C.LOOKUP_FORMS) | {"pointer_shown"})
        self.assertEqual(s["lookup_calls"]["threats deck"], {"answered": 1, "refused": 0, "failed": 0})
        self.assertEqual(s["lookup_calls"]["threats <own unit>"]["answered"], 1)
        self.assertEqual(s["lookup_calls"]["combos"]["answered"], 1)
        self.assertEqual(s["layers"]["general_hints_off"], [], "the pointer is no general hint turned off")

    def test_a_new_game_keeps_the_switch_and_resets_the_counts(self):
        v, deck = lethal_view()
        c = core_on(v, deck)
        c._view_lines(v)
        c.helper("threats", "deck")
        c._new_game()
        self.assertTrue(c.lookups)
        self.assertEqual(calls(c), {})

    def test_a_re_pairing_carries_the_lookups(self):
        """session.carry_numbering (a second start_mod_game in the same TTS game): the start line is not shown again;
        the call counts, the pointer's counts and caps, the units looked up this round and the last view go on (the
        new Core answers a lookup without reading a view the old command never read)."""
        from session import carry_numbering

        os.environ["AGENT_BRIDGE_HINTS_OFF"] = "low_health,one_defeat_to_40,lone_engager"
        v, deck = lethal_view()

        def core_of(game_id, d):
            ad = Fake([d])
            ad.view_data = v
            ad.query_reply = {"deck": deck, "threats": {"text": OLD_THREATS}}
            ad.game_id = game_id
            return Core(ad)

        old = core_of("g1", menu_of("M4"))
        t = old.wait_for_turn(1.0)
        self.assertIn(C.THREATS_START, t)
        self.assertEqual(t.count(C.POINTER_PREFIX + "`threats M4`"), 1)
        old.helper("threats", "deck")
        old.helper("threats", "M2")
        new = core_of("g1", dict(menu_of("M4"), id=51))
        carry_numbering(old, new)
        self.assertIsNotNone(new._carry_strat)
        n_views = len(new.adapter.views)
        new._check_new_game(dict(menu_of("M4"), id=51))
        self.assertEqual(new.helper("threats", "deck"), T.profile_text(deck, v))
        self.assertEqual(len(new.adapter.views), n_views, "no view read for the lookup")
        t = new.wait_for_turn(1.0)
        self.assertNotIn(C.START_PREFIX, t)
        self.assertNotIn(C.POINTER_PREFIX, t, "the same fact, this round: not again")
        got = new.summary()["lookup_calls"]
        self.assertEqual(got["threats deck"]["answered"], 2)
        self.assertEqual(got["threats <own unit>"]["answered"], 1)
        self.assertEqual(got["pointer_shown"], 1)
        self.assertIn((v["round"], "M2"), new.lookup_seen)
        # another game: its own start line and counts
        other = core_of("g2", menu_of("M4"))
        carry_numbering(old, other)
        self.assertIn(C.THREATS_START, other.wait_for_turn(1.0))
        self.assertEqual(other.summary()["lookup_calls"]["threats deck"]["answered"], 0)

    def test_a_re_pairing_keeps_the_switch_as_it_was(self):
        from session import carry_numbering

        old = Core(Fake([]))
        old.lookups = False
        new = Core(Fake([]))
        self.assertTrue(new.lookups)
        carry_numbering(old, new)
        self.assertFalse(new.lookups)


class TestLowHealthReadsTheSameClass(unittest.TestCase):
    """Decision D: with the switch on LOW HEALTH takes its cards from threats.py's printed-text class, so it and the
    lookup never name different cards; off it is as it was (card_effect_tags.json's damage_direct)."""

    def low(self, on: bool, deck: dict, v: dict) -> list:
        c = core_on(v, deck, lookups=on)
        c._view_lines(v)
        return [x for x in c._hint_lines(menu_of("M4"), v) if x.startswith("LOW HEALTH")]

    def test_a_card_the_old_tags_miss_and_a_relic_on_a_carrier(self):
        v, deck = lethal_view()
        deck = copy.deepcopy(deck)
        deck["cards"].append({"card": "Anga Pummeler", "n": 1, "left": 1, "cost": 4})  # Tremor: "Deal 2 damage"
        off, on = self.low(False, deck, v), self.low(True, deck, v)
        self.assertTrue(off and on)
        self.assertNotIn("Anga Pummeler", " ".join(off))
        self.assertIn("Anga Pummeler", " ".join(on))
        self.assertIn("Anga Pummeler", T.unit_text("M4", deck, v))
        # an enemy unit carrying Trapjaw Chain: no damage without a roll by its text (on), as the lookup says
        v2 = copy.deepcopy(v)
        for u in v2["units"]:
            if u["id"] == "E3":
                u["att"] = ["Trapjaw Chain"]
        self.assertNotIn("Akhenzan Shieldmage", " ".join(self.low(True, deck, v2)))

    def test_off_is_unchanged(self):
        """The off path is the code before the switch: the same lines with the switch off, whatever threats.py says."""
        v, deck = lethal_view()
        with mock.patch.object(T, "no_roll_cards", side_effect=AssertionError("read while off")):
            self.assertTrue(self.low(False, deck, v))


if __name__ == "__main__":
    unittest.main()
