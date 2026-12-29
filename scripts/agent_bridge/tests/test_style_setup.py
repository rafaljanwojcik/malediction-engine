"""S3 (the Decks screen): the Hard opponent's style, picked in the mod and sent by its POST /setup, reaches the
connector for one game (docs/dev/agent_bridge.md "The opponent style"): the one mapping table (core.STYLES), the
route (http_adapter.HttpAdapter._r_setup), the fallback of an unknown style, how a style combines with the process
flags (it replaces the five it names), the session's Core and handbook, and the MCP tool list and its notice.
The mod's half is spec/s3_agent_setup_style_spec.lua.

    python -m unittest scripts.agent_bridge.tests.test_style_setup
"""

from __future__ import annotations

import io
import json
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
import mcp_server  # noqa: E402
from http_adapter import HttpAdapter  # noqa: E402
from session import Session  # noqa: E402
from test_game_plan import clean_env  # noqa: E402
from test_sd import FakeClock, call, code_of  # noqa: E402

GID = "gS3setup01"
LIST = "veloma-oct-2026"  # a thundersteps list in community_decks.json (its first)
# official: the released Hard default (the host's deck guide, the combo sheet and the lookup commands kept)
OFF = {
    "plan": False,
    "lessons": False,
    "lookups": False,
    "community": None,
    "deck": None,
    "tuned": None,
    "sheet": True,
    "drop_lookups": False,
    "content": None,
}
# S407: the two Strategists are the community_plan_deck (cpd) arm's seat; they differ in their deck and content set
CPD = {
    "plan": True,
    "lessons": True,
    "lookups": True,
    "community": "plan",
    "tuned": True,
    "sheet": True,
    "drop_lookups": False,
}


class Env(unittest.TestCase):
    def setUp(self):
        self._env = mock.patch.dict(os.environ, {})
        self._env.start()
        clean_env()

    def tearDown(self):
        self._env.stop()

    def flags(self, *names):
        for n in names:
            os.environ[n] = "1"

    def tmp(self):
        d = tempfile.mkdtemp()
        self.addCleanup(lambda: shutil.rmtree(d, ignore_errors=True))
        return d


class TestMapping(Env):
    def test_official_is_everything_off(self):
        self.assertEqual(("official", OFF, True), C.resolve_style("official", "thundersteps", None))

    def test_strategist_is_plan_lookups_and_lessons(self):
        name, sw, known = C.resolve_style("strategist", "griza")
        self.assertEqual(("strategist", True), (name, known))
        # the cpr arm's treated seat without its community content: --game-plan-seat X --lessons-seat X
        # --lookups-seat X --guide-seat both (the tuned guide)
        want = {
            "plan": True,
            "lessons": True,
            "lookups": True,
            "community": None,
            "deck": None,
            "tuned": True,
            "sheet": True,
            "drop_lookups": False,
            "content": None,
        }
        self.assertEqual(want, sw)

    # AMENDED S407 (owner, 2026-12-29): mstats is the Strategist (Malediction Stats): the cpd arm's seat with the
    # Malediction Stats content set, on the Seeker's first Malediction Stats list (was the csd arm: no plan, seeker mode)
    def test_mstats_is_the_cpd_seat_with_their_content_and_the_community_deck_noted(self):
        name, sw, known = C.resolve_style("mstats", "thundersteps", {"kind": "community", "name": LIST})
        self.assertEqual(("mstats", True), (name, known))
        self.assertEqual(CPD, {k: sw[k] for k in CPD})
        self.assertEqual("mstats", sw["content"])
        self.assertEqual(LIST, sw["deck"]["name"])
        self.assertEqual("thundersteps", sw["deck"]["seeker"])
        self.assertEqual(C.community_deck_entry("thundersteps", LIST)["cards"], sw["deck"]["cards"])

    def test_mstats_notes_no_deck_it_cannot_name(self):
        for deck in (None, {"kind": "community", "name": "no-such-list"}, {"kind": "official", "name": LIST}, {}):
            with self.subTest(deck=deck):
                name, sw, known = C.resolve_style("mstats", "thundersteps", deck)
                self.assertEqual(("mstats", True, "plan", None), (name, known, sw["community"], sw["deck"]))
        # a list name of another Seeker is not this Seeker's
        self.assertIsNone(C.resolve_style("mstats", "griza", {"kind": "community", "name": LIST})[1]["deck"])

    def test_an_unknown_style_plays_official(self):
        for bad in ("nope", "", None, 3, ["official"]):
            with self.subTest(bad=bad):
                self.assertEqual(("official", OFF, False), C.resolve_style(bad, "griza"))

    def test_the_names_are_read_case_blind(self):
        self.assertEqual(("strategist", True), C.resolve_style(" Strategist ")[0::2])

    def test_the_one_table_decides(self):
        with mock.patch.dict(C.STYLES, {"official": dict(C.STYLES["official"], lookups=True)}):
            self.assertTrue(C.resolve_style("official")[1]["lookups"])
        self.assertFalse(C.resolve_style("official")[1]["lookups"])

    def test_every_style_has_a_label(self):
        self.assertEqual(set(C.STYLES), set(C.STYLE_LABELS))
        self.assertIn(C.DEFAULT_STYLE, C.STYLES)


class AdapterBase(Env):
    def adapter(self, hook=None):
        ad = HttpAdapter(clock=FakeClock(), poll_hold_s=0.05, query_timeout_s=0.2, log=lambda s: None)
        ad.on_setup = hook
        ad.new_code()
        ad.notices()
        st, r = call(ad, "/pair", {"code": code_of(ad)})
        self.assertEqual(200, st, r)
        self.tok = r["token"]
        st, hello = call(ad, "/hello", {"game_id": GID, "seat": "player2", "vm": "vm1"}, token=self.tok)
        self.assertEqual(200, st, hello)
        self.ad = ad
        return ad

    def setup(self, style, seeker="thundersteps", deck=None, gid=GID, token=True):
        body = {"game_id": gid, "vm": "vm1", "style": style, "seeker": seeker}
        if deck is not None:
            body["deck"] = deck
        return call(self.ad, "/setup", body, token=self.tok if token else None)

    def hello_again(self):
        st, r = call(self.ad, "/hello", {"game_id": GID, "seat": "player2", "vm": "vm1"}, token=self.tok)
        self.assertEqual(200, st, r)
        return r


class TestRoute(AdapterBase):
    def test_strategist_says_game_plan_and_the_next_hello_too(self):
        self.adapter()
        st, r = self.setup("strategist", deck={"kind": "official", "name": "box"})
        self.assertEqual((200, {"ok": True, "style": "strategist", "game_plan": True}), (st, r))
        self.assertIs(True, self.ad.plan_on)
        self.assertEqual("strategist", self.ad.style)
        self.assertIs(True, self.hello_again().get("game_plan"))

    def test_official_says_no_game_plan(self):
        self.adapter()
        self.ad.plan_on = True  # the process flag --game-plan
        st, r = self.setup("official")
        self.assertEqual((200, {"ok": True, "style": "official", "game_plan": False}), (st, r))
        self.assertNotIn("game_plan", self.hello_again())

    def test_an_unknown_style_is_refused_and_plays_official(self):
        self.adapter()
        self.ad.plan_on = True
        st, r = self.setup("aggro")
        self.assertEqual(400, st)
        self.assertEqual(("official", False, False), (r["style"], r["game_plan"], r["ok"]))
        self.assertIn("unknown style", r["error"])
        self.assertIs(False, self.ad.plan_on)
        self.assertEqual("official", self.ad.style)

    def test_the_hook_gets_the_style_and_decides_the_plan(self):
        got = []

        def hook(name, sw):
            got.append((name, sw))
            return False  # e.g. game_plan.py not installed

        self.adapter(hook)
        st, r = self.setup("mstats", deck={"kind": "community", "name": LIST})
        self.assertEqual((200, False), (st, r["game_plan"]))
        self.assertEqual("mstats", got[0][0])
        self.assertEqual(LIST, got[0][1]["deck"]["name"])
        self.assertIs(False, self.ad.plan_on)

    def test_token_and_game_rules_as_the_other_routes(self):
        self.adapter()
        st, _ = self.setup("strategist", token=False)
        self.assertEqual(401, st)
        st, _ = self.setup("strategist", gid="gOtherGame1")
        self.assertEqual(409, st)
        self.assertIs(False, self.ad.plan_on)
        self.assertIsNone(self.ad.style)

    def test_bad_shapes_never_break_it(self):
        self.adapter()
        for style, seeker, deck in (
            (5, None, "x"),
            ("mstats", 7, {"kind": 1, "name": None}),
            ("x" * 500, "y" * 500, []),
        ):
            with self.subTest(style=style):
                st, r = self.setup(style, seeker, deck)
                self.assertIn(st, (200, 400))
                self.assertIn(r["style"], C.STYLES)

    def test_an_older_connector_answers_404(self):
        # the mod's half reads 404 as "stay on the defaults": the route is new in this connector
        ad = HttpAdapter(clock=FakeClock(), log=lambda s: None)
        st, _ = ad.handle("/no_such", {"Content-Type": "application/json"}, b"{}")
        self.assertEqual(404, st)


class TestSession(AdapterBase):
    """The session's Core and handbook follow the style; the process flags decide without one."""

    def session(self):
        os.environ["AGENT_BRIDGE_ALLOW_SLOW"] = "1"
        os.environ["AGENT_BRIDGE_MIRROR"] = "0"
        s = Session(workdir=self.tmp())
        s.start_mod_game(port=0)
        self.addCleanup(lambda: s.core.stop() if s.core is not None else None)
        self.ad = s.core.adapter
        self.ad.new_code()
        self.ad.notices()
        st, r = call(self.ad, "/pair", {"code": code_of(self.ad)})
        self.tok = r["token"]
        call(self.ad, "/hello", {"game_id": GID, "seat": "player2", "vm": "vm1"}, token=self.tok)
        return s

    def handbook(self, s, seeker="thundersteps"):
        return s.call("handbook", {"seeker": seeker})

    def host_off_handbook(self, seeker="thundersteps"):
        with mock.patch.dict(os.environ, {}):
            clean_env()
            return C.handbook_text(seeker)

    def test_without_a_setup_the_process_flags_decide(self):
        self.flags("AGENT_BRIDGE_GAME_PLAN", "AGENT_BRIDGE_LOOKUPS")
        s = self.session()
        self.assertIsNotNone(s.core.plan)
        self.assertTrue(s.core.lookups)
        self.assertIs(True, self.ad.plan_on)
        self.assertIsNone(s.style_switches())
        self.assertIn("## Your game plan", self.handbook(s))

    def test_official_replaces_the_process_flags(self):
        self.flags("AGENT_BRIDGE_GAME_PLAN", "AGENT_BRIDGE_LESSONS", "AGENT_BRIDGE_LOOKUPS")
        os.environ["AGENT_BRIDGE_COMMUNITY"] = "seeker"
        s = self.session()
        st, r = self.setup("official")
        self.assertEqual((200, False), (st, r["game_plan"]))
        c = s.core
        self.assertEqual((None, False, False, False), (c.plan, c.plan_switch, c.lessons_switch, c.lookups))
        self.assertEqual("off", c.community_switch)
        self.assertIs(False, self.ad.plan_on)
        # the released handbook byte for byte, whatever the flags
        self.assertEqual(self.host_off_handbook(), self.handbook(s))

    def test_strategist_on_a_plain_connector(self):
        s = self.session()
        self.assertIsNone(s.core.plan)
        st, r = self.setup("strategist")
        self.assertEqual((200, True), (st, r["game_plan"]))
        c = s.core
        self.assertIsNotNone(c.plan)
        self.assertEqual((True, True, True), (c.plan_switch, c.lessons_switch, c.lookups))
        self.assertTrue(c.sheet_on, "the combo sheet stays as without a style")
        hb = self.handbook(s)
        self.assertIn("## Your game plan", hb)
        self.assertIn(C.LOOKUPS_HELP_HEAD, hb)

    def test_mstats_shows_the_advice_and_the_list(self):
        # AMENDED S407: the Strategist (Malediction Stats): the game plan, the plan mode, their content set
        s = self.session()
        st, r = self.setup("mstats", deck={"kind": "community", "name": LIST})
        self.assertEqual((200, True), (st, r["game_plan"]))
        self.assertEqual("plan", s.core.community_switch)
        self.assertEqual(LIST, s.core.deck_switch["name"])
        self.assertEqual("mstats", C.content_set())
        hb = self.handbook(s)
        self.assertIn(f"YOUR DECK LIST: {LIST}", hb)
        block, _swaps = C.community_plan_parts()
        self.assertIn(block.strip().split("\n")[0], hb)
        self.assertNotEqual(self.host_off_handbook(), hb)

    def test_malelab_plays_the_male_lab_pick_with_the_community_content(self):
        # S407: the Strategist (Male Lab): the cpd seat, the community content set, the Male Lab pick noted
        s = self.session()
        st, r = self.setup("malelab", seeker="sigrith", deck={"kind": "malelab", "name": "muie"})
        self.assertEqual((200, True, "malelab"), (st, r["game_plan"], r["style"]))
        self.assertEqual(("plan", "muie"), (s.core.community_switch, s.core.deck_switch["name"]))
        self.assertEqual("community", C.content_set())
        self.assertIn("YOUR DECK LIST: muie", self.handbook(s))

    def test_a_later_setup_replaces_the_earlier_one(self):
        s = self.session()
        self.setup("strategist")
        self.setup("official")
        self.assertIsNone(s.core.plan)
        self.assertFalse(s.core.lookups)
        self.assertEqual(self.host_off_handbook(), self.handbook(s))

    def test_the_style_stays_for_a_new_game_and_a_new_core(self):
        s = self.session()
        self.setup("strategist")
        s.core._new_game()
        self.assertIsNotNone(s.core.plan)
        self.assertIsNotNone(s.core.style, "the style is kept across games")
        self.assertTrue(s.core.style["plan"])
        self.assertIn("## Your game plan", self.handbook(s))
        self.assertEqual("strategist", s.style["name"])
        s.start_mod_game(port=0)  # the agent's new start_mod_game: a new Core and adapter
        self.assertIsNotNone(s.core.plan)
        self.assertTrue(s.core.lookups)
        self.assertIs(True, s.core.adapter.plan_on)
        self.assertEqual(s.apply_style, s.core.adapter.on_setup)


class TestMcp(Env):
    def server(self):
        self.out = io.StringIO()
        srv = mcp_server.Server(out=self.out)
        return srv

    def msgs(self):
        lines = [json.loads(x) for x in self.out.getvalue().splitlines() if x.strip()]
        self.out.seek(0)
        self.out.truncate()
        return lines

    def rules(self, srv, n=1):
        srv.handle({"jsonrpc": "2.0", "id": n, "method": "tools/call", "params": {"name": "rules", "arguments": {}}})
        return self.msgs()

    def tool_names(self, srv):
        srv.handle({"jsonrpc": "2.0", "id": 99, "method": "tools/list"})
        return [t["name"] for t in self.msgs()[-1]["result"]["tools"]]

    def test_the_capability_says_the_list_changes(self):
        self.assertIs(True, self.server().capabilities()["tools"]["listChanged"])

    def test_strategist_adds_tools_notifies_and_tells_the_agent_once(self):
        srv = self.server()
        self.assertNotIn("plan", self.tool_names(srv))
        srv.session.apply_style(*C.resolve_style("strategist")[:2])
        out = self.rules(srv)
        self.assertEqual("notifications/tools/list_changed", out[0]["method"])
        text = out[1]["result"]["content"][0]["text"]
        self.assertTrue(text.startswith("NOTICE: the player picked the Strategist"), text[:200])
        self.assertIn("new tools: plan, lessons", text.split("\n")[0])
        self.assertIn("Call handbook again", text.split("\n")[0])
        names = self.tool_names(srv)
        self.assertTrue({"plan", "lessons"} <= set(names))
        out = self.rules(srv, 2)
        self.assertEqual(1, len(out))
        self.assertNotIn("NOTICE: the player picked", out[0]["result"]["content"][0]["text"])

    def test_a_tool_of_the_style_is_callable_only_with_it(self):
        srv = self.server()
        srv.handle({"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": "plan", "arguments": {}}})
        self.assertEqual(-32602, self.msgs()[0]["error"]["code"])
        srv.session.apply_style(*C.resolve_style("strategist")[:2])
        srv.handle({"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": "plan", "arguments": {}}})
        out = self.msgs()
        self.assertIn("result", out[-1])

    def test_official_on_a_plain_connector_changes_nothing(self):
        srv = self.server()
        srv.session.apply_style(*C.resolve_style("official")[:2])
        out = self.rules(srv)
        self.assertEqual(1, len(out))
        self.assertNotIn("NOTICE: the player picked", out[0]["result"]["content"][0]["text"])

    def test_official_on_a_flagged_connector_takes_the_tools_away(self):
        self.flags("AGENT_BRIDGE_GAME_PLAN", "AGENT_BRIDGE_LESSONS")
        srv = self.server()
        self.assertIn("plan", self.tool_names(srv))
        srv.session.apply_style(*C.resolve_style("official")[:2])
        out = self.rules(srv)
        self.assertEqual("notifications/tools/list_changed", out[0]["method"])
        self.assertIn("tools gone: plan, lessons", out[1]["result"]["content"][0]["text"].split("\n")[0])
        self.assertIs(mcp_server.TOOLS, srv.tools)

    def test_mstats_adds_the_plan_tools_and_tells_the_handbook_changed(self):
        # AMENDED S407: the Strategist (Malediction Stats) is the cpd seat: the plan and lessons tools come, the lookups
        # stay (was the csd arm: the lookups went)
        srv = self.server()
        srv.session.apply_style(*C.resolve_style("mstats", "thundersteps", {"kind": "community", "name": LIST})[:2])
        out = self.rules(srv)
        self.assertEqual("notifications/tools/list_changed", out[0]["method"])
        first = out[1]["result"]["content"][0]["text"].split("\n")[0]
        self.assertTrue(first.startswith("NOTICE: the player picked the Strategist, Malediction Stats"), first)
        self.assertIn("new tools: plan, lessons", first)
        self.assertNotIn("tools gone", first)

    def test_the_handbook_resource_and_the_briefing_follow_the_style(self):
        self.flags("AGENT_BRIDGE_GAME_PLAN")
        srv = self.server()

        def served():
            srv.handle(
                {"jsonrpc": "2.0", "id": 5, "method": "resources/read", "params": {"uri": "malediction://handbook"}}
            )
            hb = self.msgs()[0]["result"]["contents"][0]["text"]
            srv.handle({"jsonrpc": "2.0", "id": 6, "method": "prompts/get", "params": {"name": "briefing"}})
            pr = self.msgs()[0]["result"]["messages"][0]["content"]["text"]
            return hb, pr

        hb, pr = served()
        self.assertIn("## Your game plan", hb)
        self.assertIn("## Your game plan", pr)
        srv.session.apply_style(*C.resolve_style("official")[:2])
        hb, pr = served()
        self.assertNotIn("## Your game plan", hb)
        self.assertNotIn("## Your game plan", pr)
        srv.session.apply_style(*C.resolve_style("mstats")[:2])
        block, _s = C.community_plan_parts()
        self.assertIn(block.strip().split("\n")[0], served()[0])

    def test_the_decks_resource_follows_the_style(self):
        os.environ["AGENT_BRIDGE_COMMUNITY"] = "seeker"
        srv = self.server()

        def decks():
            srv.handle(
                {"jsonrpc": "2.0", "id": 7, "method": "resources/read", "params": {"uri": "malediction://decks"}}
            )
            return self.msgs()[0]["result"]["contents"][0]["text"]

        flagged = decks()
        srv.session.apply_style(*C.resolve_style("official")[:2])
        with mock.patch.dict(os.environ, {}):
            clean_env()
            plain = C.decks_text()
        self.assertEqual(plain, decks())
        # AMENDED S407: the Strategist (Malediction Stats) reads the plan mode's guide (the tuned one), not the host's
        # seeker mode
        srv.session.apply_style(*C.resolve_style("mstats")[:2])
        self.assertNotEqual(flagged, decks())
        self.assertEqual(C.decks_text("plan", True), decks())


ROW = {"index": 1, "p1": "griza", "p2": "thundersteps", "seed": 3, "plan_seat": "p1"}


def _arm_handbook(arm: str, row: dict, drop_flags=(), notes: bool = False) -> str:
    """The treated seat's handbook as the evaluation arm's `serve` arguments give it (eval_pairs.seat_handbook), with
    the flags named in `drop_flags` (and their values) left out."""
    import eval_pairs as E

    args = E.serve_args(row, "tok", "wd", arm=arm, notes_file="notes.json" if notes else None, against="released")
    for f in drop_flags:
        i = args.index(f)
        del args[i : i + 2]
    seat = "player1" if row["plan_seat"] == "p1" else "player2"
    game = {"args": args, "seekers": {"player1": row["p1"], "player2": row["p2"]}}
    return E.seat_handbook(game, seat)


def _style_handbook(style: str, seeker: str, deck=None) -> str:
    """The handbook a live game with `style` serves (a headless Core: live False, as the arm's two-seat host)."""
    import types

    sw = C.resolve_style(style, seeker, deck)[1]
    core = types.SimpleNamespace(two_seat=True, seat_switched=False, style=sw)
    # (S407: the style's content set, as Core.set_style sets it)
    C.set_content_set(sw.get("content"))
    try:
        return C.handbook_text(seeker, **C.seat_handbook_kw(core))
    finally:
        C.set_content_set(None)


class TestArms(Env):
    """Owner (2026-12-28): Strategist is the plan + lookups + notes design exactly as its last evaluation arm ran it
    (community_plan, cpr) WITHOUT the community content; Malediction Stats powered is exactly the community_deck (csd)
    arm. One mapping table (core.STYLES) holds both."""

    def test_strategist_reads_the_cpr_arm_without_community(self):
        import eval_pairs as E

        for seeker in ("griza", "thundersteps", "polinore"):
            with self.subTest(seeker=seeker):
                row = dict(ROW, p1=seeker)
                arm = _arm_handbook(
                    "community_plan", row, drop_flags=(E.COMMUNITY_SEAT_FLAG, E.COMMUNITY_MODE_FLAG), notes=True
                )
                self.assertEqual(arm, _style_handbook("strategist", seeker))

    # AMENDED S407 (owner, 2026-12-29): Strategist (Male Lab) reads the cpd arm, Strategist (Malediction Stats) the
    # mpd arm (cpd with --content-set mstats); was "mstats reads the csd arm"
    def test_the_two_strategists_read_the_cpd_and_mpd_arms(self):
        import two_seats as T

        for seeker in ("thundersteps", "griza", "polinore"):
            with self.subTest(seeker=seeker):
                row = dict(ROW, p1=seeker)
                first = T.community_list(seeker)["name"]
                cpd = _arm_handbook("community_plan_deck", row, notes=True)
                self.assertIn(f"YOUR DECK LIST: {first}", cpd)
                self.assertEqual(cpd, _style_handbook("malelab", seeker, {"kind": "malelab", "name": first}))
                mpd = _arm_handbook("mstats_plan_deck", row, notes=True)
                self.assertEqual(mpd, _style_handbook("mstats", seeker, {"kind": "community", "name": first}))
                self.assertNotEqual(cpd, mpd)

    def test_the_strategist_guide_is_the_tuned_one_and_the_plan_checks_against_it(self):
        sw = C.resolve_style("strategist", "griza")[1]
        hb = _style_handbook("strategist", "griza")
        tuned = C._deck_section("griza", True, "off")
        released = C._deck_section("griza", False, "off")
        self.assertNotEqual(tuned, released, "griza has a tuned section")
        self.assertIn(tuned.strip(), hb)
        core = C.Core(None)
        core.set_style(sw)
        self.assertIs(True, core.guide_switch)
        core.my_seeker = "griza"
        self.assertEqual(tuned, core._plan_ctx()["guide_text"])

    def test_the_plan_check_reads_the_guide_the_handbook_shows_without_a_style(self):
        # U9: the lookups on and no guide switch: the handbook shows the released section; so does the plan's check
        os.environ["AGENT_BRIDGE_LOOKUPS"] = "1"
        os.environ["AGENT_BRIDGE_GAME_PLAN"] = "1"
        core = C.Core(None)
        core.my_seeker = "griza"
        released = C._deck_section("griza", False, "off")
        self.assertIn(released.strip(), C.handbook_text("griza"))
        self.assertEqual(released, core._plan_ctx()["guide_text"])

    def test_mstats_on_a_core_has_the_sheet_and_the_lookups(self):
        # AMENDED S407: the cpd seat's (was: none, the csd arm's)
        core = C.Core(None)
        core.set_style(C.resolve_style("mstats", "thundersteps", {"kind": "community", "name": LIST})[1])
        self.assertEqual((True, True), (core.sheet_on, core.lookups))
        core.set_style(C.resolve_style("official")[1])
        self.assertTrue(core.sheet_on, "official keeps the released sheet")
        self.assertIsNone(core.guide_switch, "official reads the host's deck guide")

    def test_the_two_seat_guard_ignores_a_style_on_a_seat_with_its_own_switches(self):
        # U14: a two-seat host's seat (set_seat_switches) never follows a /setup style for its handbook
        import types

        st = C.resolve_style("strategist", "griza")[1]
        core = types.SimpleNamespace(
            two_seat=True,
            seat_switched=True,
            style=st,
            plan_switch=False,
            lessons_switch=False,
            lookups_switch=False,
            guide_switch=None,
            community_switch=None,
            deck_switch=None,
        )
        kw = C.seat_handbook_kw(core)
        self.assertEqual((False, False, False), (kw["plan"], kw["lessons"], kw["lookups"]))
        self.assertNotIn("## Your game plan", C.handbook_text("griza", **kw))


class TestLabels(Env):
    def test_strategist_promises_no_notes_the_connector_does_not_have(self):
        # nothing ships a notes store (scripts/build_mcpb.py); AGENT_BRIDGE_NOTES_FILE unset: no notes
        label = C.style_label("strategist")
        self.assertIn("Strategist", label)
        self.assertNotIn("notes from earlier games", label)
        self.assertIn("no notes", label)
        # what it really gets: the game plan and the lookups; nothing promises lessons or learning
        self.assertIn("game plan and lookups", label)
        self.assertNotIn("lessons", label)
        self.assertNotIn("learn", label)

    def test_strategist_names_the_notes_when_a_store_is_set(self):
        import notes_view as NV

        with mock.patch.object(NV, "snapshot", return_value={"live": 3, "sha": "ab", "n": 3}):
            self.assertIn("notes from earlier games", C.style_label("strategist"))

    def test_the_other_labels_are_the_table_s(self):
        for k in ("official", "malelab", "mstats"):
            self.assertEqual(C.STYLE_LABELS[k], C.style_label(k))


class TestCliHost(Env):
    """U15: the single-seat `cli.py serve --mod` host follows the game's style for plan / lessons / the lookups."""

    def req(self, fn, style):
        import cli

        body = json.dumps({"fn": fn, "args": {}}).encode()
        headers = {"Authorization": "Bearer tok", "Content-Type": "application/json", "Host": "127.0.0.1:1"}
        return cli.check_request(headers, body, "tok", None, style)[0]

    def test_strategist_opens_plan_and_lessons_on_a_plain_host(self):
        st = C.resolve_style("strategist")[1]
        self.assertEqual((400, 400), (self.req("plan", None), self.req("lessons", None)))
        self.assertEqual((200, 200), (self.req("plan", st), self.req("lessons", st)))

    def test_official_closes_them_on_a_flagged_host(self):
        self.flags("AGENT_BRIDGE_GAME_PLAN", "AGENT_BRIDGE_LESSONS")
        self.assertEqual(200, self.req("plan", None))
        st = C.resolve_style("official")[1]
        self.assertEqual((400, 400), (self.req("plan", st), self.req("lessons", st)))
        self.assertEqual((200, 200), (self.req("threats", st), self.req("combos", st)))

    def test_mstats_opens_the_plan_and_the_lookups_as_the_cpd_seat(self):
        # AMENDED S407 (was: refused the lookups, the csd arm)
        for style in ("mstats", "malelab"):
            st = C.resolve_style(style, "thundersteps", {"kind": "community", "name": LIST})[1]
            self.assertEqual((200, 200), (self.req("threats", st), self.req("combos", st)), style)
            self.assertEqual((200, 200), (self.req("plan", st), self.req("lessons", st)), style)

    def test_the_server_feeds_the_session_s_style_to_the_check(self):
        """cli.serve's handler (do_POST) reads the session's style for every request: `plan` is refused on a plain
        host until the session holds the Strategist, then it reaches the session."""
        import cli
        import session as S

        made, caught = [], {}

        class Rec(S.Session):
            def __init__(self, *a, **k):
                super().__init__(*a, **k)
                made.append(self)

        class FakeHttpd:
            def serve_forever(self):
                pass

            def shutdown(self):
                pass

        def fake_httpd(port, handler):
            caught["H"] = handler
            return FakeHttpd()

        tmp = self.tmp()
        tok_file = Path(tmp) / "tok"
        with (
            mock.patch.object(cli, "Session", Rec),
            mock.patch.object(cli, "make_httpd", side_effect=fake_httpd),
            mock.patch.object(sys, "stdout", io.TextIOWrapper(io.BytesIO(), encoding="utf-8")),
        ):
            self.assertEqual(0, cli.main(["--token-file", str(tok_file), "serve", "--no-game", "--workdir", tmp]))
        H, sess = caught["H"], made[0]
        token = tok_file.read_text(encoding="utf-8").strip()

        def post(fn):
            body = json.dumps({"fn": fn, "args": {}}).encode()
            h = H.__new__(H)
            h.headers = {
                "Authorization": f"Bearer {token}",
                "Content-Type": "application/json",
                "Host": "127.0.0.1:1",
                "Content-Length": str(len(body)),
            }
            h.rfile = io.BytesIO(body)
            got = []
            h.reply = lambda code, text: got.append((code, text))
            with mock.patch.object(sess, "call", return_value="called"):
                h.do_POST()
            return got[0]

        self.assertTrue(post("plan")[1].startswith("refused: unknown function"), post("plan"))
        sess.apply_style(*C.resolve_style("strategist")[:2])
        self.assertEqual((200, "called"), post("plan"))
        sess.apply_style(*C.resolve_style("official")[:2])
        self.assertTrue(post("plan")[1].startswith("refused: unknown function"))


class TestForgetStyle(AdapterBase):
    """U7 (connector half): a new game that sends no /setup of its own never plays the last game's style."""

    def session(self):
        os.environ["AGENT_BRIDGE_ALLOW_SLOW"] = "1"
        os.environ["AGENT_BRIDGE_MIRROR"] = "0"
        s = Session(workdir=self.tmp())
        s.start_mod_game(port=0)
        self.addCleanup(lambda: s.core.stop() if s.core is not None else None)
        self.ad = s.core.adapter
        self.ad.new_code()
        self.ad.notices()
        st, r = call(self.ad, "/pair", {"code": code_of(self.ad)})
        self.tok = r["token"]
        call(self.ad, "/hello", {"game_id": GID, "seat": "player2", "vm": "vm1"}, token=self.tok)
        return s

    def hello(self, gid):
        st, r = call(self.ad, "/hello", {"game_id": gid, "seat": "player2", "vm": "vm1"}, token=self.tok)
        self.assertEqual(200, st, r)
        return r

    def test_a_new_game_without_its_setup_plays_the_process_flags(self):
        s = self.session()
        self.setup("strategist")
        self.assertIsNotNone(s.core.plan)
        call(self.ad, "/bye", {"game_id": GID, "vm": "vm1", "reason": "over", "result": {}}, token=self.tok)
        r = self.hello("gS3setup02")
        self.assertNotIn("game_plan", r, "the hello of the new game does not say the old style's plan")
        self.assertIsNone(s.style)
        self.assertIsNone(self.ad.style)
        self.assertIs(False, self.ad.plan_on)
        self.assertIsNone(s.core.plan)
        self.assertFalse(s.core.lookups)

    def test_the_same_game_said_hello_again_keeps_its_style(self):
        s = self.session()
        self.setup("strategist")
        r = self.hello(GID)
        self.assertIs(True, r.get("game_plan"))
        self.assertEqual("strategist", s.style["name"])

    def test_a_new_adapter_of_the_same_game_keeps_its_style(self):
        s = self.session()
        self.setup("strategist")
        s.start_mod_game(port=0)  # the agent's new start_mod_game: a new adapter, the same TTS game
        self.ad = s.core.adapter
        self.ad.new_code()
        self.ad.notices()
        st, r = call(self.ad, "/pair", {"code": code_of(self.ad)})
        self.tok = r["token"]
        self.assertIs(True, self.hello(GID).get("game_plan"))
        self.assertEqual("strategist", s.style["name"])
        self.assertIsNotNone(s.core.plan)

    def test_a_new_adapter_of_another_game_forgets_it(self):
        s = self.session()
        self.setup("strategist")
        s.start_mod_game(port=0)
        self.ad = s.core.adapter
        self.ad.new_code()
        self.ad.notices()
        st, r = call(self.ad, "/pair", {"code": code_of(self.ad)})
        self.tok = r["token"]
        self.assertNotIn("game_plan", self.hello("gS3setup03"))
        self.assertIsNone(s.style)
        self.assertIsNone(s.core.plan)


class TestMcpLookups(Env):
    def test_mstats_keeps_the_lookups_as_the_cpd_seat(self):
        # AMENDED S407 (was: the lookups taken away, the csd arm)
        out = io.StringIO()
        srv = mcp_server.Server(out=out)
        srv.session.apply_style(*C.resolve_style("mstats", "thundersteps", {"kind": "community", "name": LIST})[:2])
        names = [t["name"] for t in srv.current_tools()]
        for need in ("threats", "combos", "odds", "plan", "lessons"):
            self.assertIn(need, names)
        srv.handle({"jsonrpc": "2.0", "id": 5, "method": "resources/read", "params": {"uri": "malediction://handbook"}})
        hb = json.loads(out.getvalue().splitlines()[-1])["result"]["contents"][0]["text"]
        self.assertIn(C.LOOKUPS_HELP_HEAD, hb)
        srv.session.apply_style(*C.resolve_style("official")[:2])
        self.assertIn("threats", [t["name"] for t in srv.current_tools()])

    def test_the_decks_resource_reads_the_style_s_guide(self):
        # a connector started with --released-guides: the Strategist (the cpr arm's --guide-seat both) reads tuned
        os.environ["AGENT_BRIDGE_TUNED_GUIDES"] = "0"
        out = io.StringIO()
        srv = mcp_server.Server(out=out)

        def decks():
            srv.handle(
                {"jsonrpc": "2.0", "id": 7, "method": "resources/read", "params": {"uri": "malediction://decks"}}
            )
            return json.loads(out.getvalue().splitlines()[-1])["result"]["contents"][0]["text"]

        tuned = C._deck_section("griza", True, "off").strip()
        self.assertNotIn(tuned, decks())
        srv.session.apply_style(*C.resolve_style("strategist")[:2])
        self.assertIn(tuned, decks())
        srv.session.apply_style(*C.resolve_style("official")[:2])
        self.assertNotIn(tuned, decks(), "official keeps the host's guide")


if __name__ == "__main__":
    unittest.main()
