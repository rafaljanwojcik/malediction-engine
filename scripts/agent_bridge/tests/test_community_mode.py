"""The community mode (docs/dev/agent_game_plan.md, "The community advice"): general advice from the Malediction Stats
and Seekers of the Malediction material, OFF by default.

1. HANDBOOK_COMMUNITY.md: a credit line, the block added to the handbook, and the HANDBOOK.md passages it swaps while
   on (each OLD passage must stand in HANDBOOK.md exactly once: this fails when HANDBOOK.md changes under it).
2. Off (AGENT_BRIDGE_COMMUNITY unset or "0"): every handbook byte for byte as without the mode.
3. "general": stacked on what the seat reads today (the tuned guide stays): the swaps and the block. "seeker": the
   same, and the Seeker's section from DECKS_COMMUNITY.md when it has one (a fixture here); else what the seat reads
   otherwise. No new yielding rule (the tuned guide still yields to the lookups, as before).
4. Per seat: `serve --two-seats --community-seat p1|p2|both|none [--community-mode general|seeker]`; host-wide
   `serve --community MODE`, `mcp_server.py --community MODE`.
5. eval_pairs: arms community_general and community_seeker (the tuned arm's seat with the community mode) against
   released; every written brief carries its seat's handbook; the manifest records each seat's handbook; `analyze`
   reports the delivery check; mine_games counts the replies over 30,000 characters.
6. Size: a loose sanity bound only (the 29,000 margin belongs to the test pilots' tool, not to the content).
7. build_mcpb ships HANDBOOK_COMMUNITY.md, and DECKS_COMMUNITY.md when present.

    python -m unittest scripts.agent_bridge.tests.test_community_mode
"""

from __future__ import annotations

import contextlib
import io
import os
import re
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parents[1]
REPO = HERE.parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(REPO / "scripts"))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import build_mcpb as B  # noqa: E402
import cli  # noqa: E402
import core as C  # noqa: E402
import eval_pairs as E  # noqa: E402
import two_seats as T  # noqa: E402
from core import Core  # noqa: E402
from test_core import Fake  # noqa: E402
from test_game_plan import clean_env  # noqa: E402

SEEKERS = sorted(set(C.SEEKER_CARDS.values()))
REPLY_CAP = 40_000  # test_s292_handbook.REPLY_CAP
HEAD = "## Community advice"
POWER = "Signature combos ("  # the tuned block's heading (test_s323_tuned_guide)
KW = {"token_dir": "T", "workdir_base": "W"}
ENVS = ("AGENT_BRIDGE_COMMUNITY",)


def sections(text: str) -> dict:
    out = {}
    for p in re.split(r"(?m)^(?=## )", text):
        if p.startswith("## "):
            out[p.split("\n", 1)[0][3:].strip().lower()] = p
    return out


def raw_handbook() -> str:
    return (HERE / "HANDBOOK.md").read_text(encoding="utf-8")


def released_handbook(key: str, live: bool = False) -> str:
    """HANDBOOK.md and the Seeker's DECKS.md section, written out here (the handbook with every switch off)."""
    return C._drop_live_only(raw_handbook(), live) + "\n\n" + sections((HERE / "DECKS.md").read_text("utf-8"))[key]


FIXTURE = "## griza\nGRIZA COMMUNITY GUIDE: a fixture line.\n\n## nartak\nNARTAK COMMUNITY GUIDE.\n"


class EnvCase(unittest.TestCase):
    def setUp(self):
        self._env = mock.patch.dict(os.environ, {})
        self._env.start()
        clean_env()
        for k in ENVS:
            os.environ.pop(k, None)

    def tearDown(self):
        self._env.stop()

    def fixture(self, text: str = FIXTURE):
        """DECKS_COMMUNITY.md replaced by a fixture for this test."""
        d = tempfile.TemporaryDirectory()
        self.addCleanup(d.cleanup)
        p = Path(d.name) / "DECKS_COMMUNITY.md"
        p.write_text(text, encoding="utf-8")
        patcher = mock.patch.object(C, "DECKS_COMMUNITY_PATH", p)
        patcher.start()
        self.addCleanup(patcher.stop)
        return p


# ------------------------------------------------------------------------------------------------ 1. the file


class TestFile(unittest.TestCase):
    def setUp(self):
        self.text = (HERE / "HANDBOOK_COMMUNITY.md").read_text(encoding="utf-8")
        self.block, self.swaps = C.community_parts()

    def test_credit_line_first(self):
        self.assertEqual(
            self.text.split("\n", 1)[0],
            "Based on Malediction Stats and Seekers of the Malediction community material.",
        )

    def test_the_block(self):
        self.assertTrue(self.block.startswith(HEAD), self.block[:60])
        self.assertTrue(self.block.endswith("\n"))
        self.assertGreater(len(self.block), 1_800)
        # no size budget on the content (S322 review: the 2,600 cap went); only the whole-handbook sanity bound
        self.assertLess(len(self.block), SANITY_BOUND)
        lines = [x for x in self.block.split("\n")[1:] if x.strip()]
        self.assertTrue(all(x.startswith(("- ", "  ")) for x in lines), lines)
        self.assertNotIn("<!--", self.block)
        self.assertIn("suggestions, never orders", self.block.split("\n", 1)[0])

    def test_every_swap_names_its_source(self):
        _b, swaps = C.community_parts(sources=True)
        self.assertEqual(len(swaps), len(self.swaps))
        for src, _old, _new in swaps:
            self.assertTrue(src.strip(), "each swap names the community material that contradicts its OLD passage")

    def test_the_scoreless_middle_is_kept(self):
        olds = "\n".join(o for o, _n in self.swaps)
        self.assertNotIn("## The scoreless middle", olds)
        self.assertNotIn("Arrive together", olds)

    def test_every_old_passage_stands_once_in_handbook(self):
        hb = raw_handbook()
        self.assertGreaterEqual(len(self.swaps), 2)
        for old, new in self.swaps:
            self.assertEqual(hb.count(old), 1, old[:70])
            self.assertNotEqual(old, new)
            self.assertNotIn(C.LIVE_ONLY, old)

    def test_the_named_contradictions_are_swapped(self):
        olds = "\n".join(o for o, _n in self.swaps)
        self.assertIn("Play proactively and aggressively", olds)
        self.assertIn("Low odds are not a reason to pass", olds)
        self.assertIn("## The deck race: plan it from round 1", olds)

    def test_no_local_paths(self):
        for f in ("HANDBOOK_COMMUNITY.md", "DECKS_COMMUNITY.md"):
            text = (HERE / f).read_text(encoding="utf-8")
            for bad in ("C:\\", "C:/", "/Users/", "scratchpad", "malediction-repos"):
                self.assertNotIn(bad, text, f)
            # a user's home folder on any drive or system (names no one)
            self.assertIsNone(re.search(r"(?i)(?:\b[a-z]:[\\/]+users[\\/]+|/home/)[^\s\\/]+", text), f)


# ---------------------------------------------------------------------------------------------- 2. the switch


class TestSwitch(EnvCase):
    def test_off_by_default(self):
        self.assertIsNone(C.community_mode())
        for v, want in (("0", None), ("", None), ("bogus", None), ("general", "general"), ("seeker", "seeker"),
                        ("GENERAL", "general")):  # fmt: skip
            os.environ["AGENT_BRIDGE_COMMUNITY"] = v
            self.assertEqual(C.community_mode(), want, v)

    def test_off_is_the_handbook_byte_for_byte(self):
        for k in SEEKERS:
            for live in (False, True):
                for plan in (False, True):
                    for tuned in (None, False, True):
                        base = C.handbook_text(k, strategy=False, plan=plan, lessons=plan, live=live, tuned=tuned)
                        self.assertNotIn(HEAD, base)
                        for off in ("off", "0", False):
                            got = C.handbook_text(
                                k, strategy=False, plan=plan, lessons=plan, live=live, tuned=tuned, community=off
                            )
                            self.assertEqual(got, base, (k, live, plan, tuned, off))
                        os.environ["AGENT_BRIDGE_COMMUNITY"] = "0"
                        self.assertEqual(
                            C.handbook_text(k, strategy=False, plan=plan, lessons=plan, live=live, tuned=tuned), base
                        )
                        os.environ.pop("AGENT_BRIDGE_COMMUNITY")
            # and against the released file itself
            self.assertEqual(C.handbook_text(k, strategy=False, live=False, tuned=False), released_handbook(k))

    def test_off_decks_resource_and_mcp_handbook(self):
        import mcp_server

        before = C.decks_text()
        hb_before = mcp_server.handbook_file_text(raw_handbook())
        os.environ["AGENT_BRIDGE_COMMUNITY"] = "0"
        self.assertEqual(C.decks_text(), before)
        self.assertEqual(mcp_server.handbook_file_text(raw_handbook()), hb_before)
        self.assertNotIn(HEAD, hb_before)


# --------------------------------------------------------------------------------------- 3. general and seeker


class TestGeneral(EnvCase):
    def test_block_and_swaps(self):
        block, swaps = C.community_parts()
        for k in SEEKERS:
            hb = C.handbook_text(k, strategy=False, live=False, community="general")
            self.assertIn(block.rstrip("\n"), hb)
            for old, new in swaps:
                self.assertIn(new, hb, new[:50])
                self.assertNotIn(old, hb, old[:50])
            # after the handbook, before the Seeker's deck guide
            guide = C._deck_section(k, None, "off").rstrip("\n")
            self.assertTrue(hb.rstrip("\n").endswith(guide), k)
            self.assertLess(hb.index(HEAD), hb.index(guide))
            self.assertLess(hb.index("## Hidden information"), hb.index(HEAD))

    def test_env_is_the_same_as_the_parameter(self):
        os.environ["AGENT_BRIDGE_COMMUNITY"] = "general"
        self.assertEqual(
            C.handbook_text("griza", strategy=False, live=False),
            C.handbook_text("griza", strategy=False, live=False, community="general"),
        )
        self.assertIn(HEAD, C.handbook_text("griza", strategy=False, live=False))

    def test_it_stacks_on_todays_handbook(self):
        # the tuned guide stays (the host's default); the text is today's with the swaps and the block
        block, swaps = C.community_parts()
        for k in SEEKERS:
            for tuned in (None, False, True):
                base = C.handbook_text(k, strategy=False, live=False, tuned=tuned)
                on = C.handbook_text(k, strategy=False, live=False, tuned=tuned, community="general")
                guide = C._deck_section(k, C.tuned_guides_on() if tuned is None else tuned, "off")
                want = C._apply_swaps(base[: base.index(guide)].rstrip("\n"), swaps) + "\n\n" + block + "\n\n" + guide
                self.assertEqual(on, want, (k, tuned))
        self.assertIn(POWER, C.handbook_text("griza", strategy=False, live=False, community="general"))
        self.assertIn(POWER, C._deck_guide("griza", None, "general"))

    def test_without_a_seeker_the_block_alone(self):
        hb = C.handbook_text(None, strategy=False, live=False, community="general")
        self.assertIn(HEAD, hb)

    def test_a_stale_swap_is_skipped(self):
        text = (HERE / "HANDBOOK_COMMUNITY.md").read_text(encoding="utf-8")
        text += "\n### SWAP\nOLD:\n~~~\nTHIS PASSAGE IS NOT IN THE HANDBOOK\n~~~\nNEW:\n~~~\nREPLACED\n~~~\n"
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / "HANDBOOK_COMMUNITY.md"
            p.write_text(text, encoding="utf-8")
            with mock.patch.object(C, "HANDBOOK_COMMUNITY_PATH", p):
                hb = C.handbook_text("griza", strategy=False, live=False, community="general")
                self.assertNotIn("REPLACED", hb)
                self.assertIn(HEAD, hb)
            with mock.patch.object(C, "HANDBOOK_COMMUNITY_PATH", Path(d) / "missing.md"):
                self.assertEqual(C.community_parts(), ("", []))

    def test_no_yield_to_the_lookups(self):
        os.environ["AGENT_BRIDGE_COMMUNITY"] = "general"
        on = C.handbook_text("griza", strategy=False, live=False, lookups=True)
        self.assertIn(HEAD, on, "the community mode does not yield to the lookups")
        self.assertNotIn(POWER, on, "the tuned guide yields to the lookups, as before")


class TestSeeker(EnvCase):
    def test_the_fixture_section(self):
        self.fixture()
        hb = C.handbook_text("griza", strategy=False, live=False, community="seeker")
        self.assertIn("GRIZA COMMUNITY GUIDE", hb)
        released = [x for x in sections((HERE / "DECKS.md").read_text("utf-8"))["griza"].split("\n")[1:] if x.strip()]
        self.assertNotIn(released[0], hb)
        self.assertIn(HEAD, hb)
        self.assertTrue(hb.rstrip("\n").endswith("GRIZA COMMUNITY GUIDE: a fixture line."))
        self.assertIn("GRIZA COMMUNITY GUIDE", C._deck_guide("griza", None, "seeker"))
        self.assertNotIn("GRIZA COMMUNITY GUIDE", C.handbook_text("griza", strategy=False, community="general"))

    def test_a_missing_section_falls_back(self):
        self.fixture()
        for k in ("auric", "sigrith"):
            self.assertEqual(
                C.handbook_text(k, strategy=False, live=False, community="seeker"),
                C.handbook_text(k, strategy=False, live=False, community="general"),
                k,
            )
        # the tuned section (today's default) when the community file has none
        self.assertIn(POWER, C.handbook_text("sigrith", strategy=False, live=False, community="seeker"))
        self.assertNotIn(POWER, C.handbook_text("sigrith", strategy=False, live=False, community="seeker", tuned=False))

    def test_a_missing_file_falls_back(self):
        with mock.patch.object(C, "DECKS_COMMUNITY_PATH", HERE / "no_such_file.md"):
            for k in ("griza", "auric"):
                self.assertEqual(
                    C.handbook_text(k, strategy=False, live=False, community="seeker"),
                    C.handbook_text(k, strategy=False, live=False, community="general"),
                )

    def test_a_heading_is_never_a_prefix(self):
        self.fixture("## grizaX\nWRONG\n")
        self.assertNotIn("WRONG", C.handbook_text("griza", strategy=False, community="seeker"))

    def test_the_decks_resource(self):
        self.fixture()
        os.environ["AGENT_BRIDGE_COMMUNITY"] = "seeker"
        got = sections(C.decks_text())
        self.assertIn("GRIZA COMMUNITY GUIDE", got["griza"])
        self.assertEqual(got["auric"], sections((HERE / "DECKS.md").read_text("utf-8"))["auric"])
        self.assertIn(POWER, got["sigrith"], "the tuned guide stays where the community file has no section")


class TestStacking(unittest.TestCase):
    """The real DECKS_COMMUNITY.md stacks on what the seat reads today (owner's rule; S322 review): each community
    Seeker section holds every non-empty line of its base section -- the Seeker's DECKS_TUNED.md section, else its
    DECKS.md section -- verbatim. A community note may sit beside a base line but never replaces it. Only a line whose
    CLAIM the community material directly contradicts may be absent, and it is listed here with its source."""

    # seeker -> {base line: the community source that contradicts its claim}
    ALLOWED_ABSENT: dict = {}

    def test_every_base_line_is_in_the_community_section(self):
        tuned = sections((HERE / "DECKS_TUNED.md").read_text(encoding="utf-8"))
        released = sections((HERE / "DECKS.md").read_text(encoding="utf-8"))
        community = sections((HERE / "DECKS_COMMUNITY.md").read_text(encoding="utf-8"))
        keys = [k for k in community if k in released]
        self.assertGreaterEqual(len(keys), 8, keys)
        for k in keys:
            base = tuned.get(k) or released[k]
            have = set(community[k].split("\n"))
            allowed = self.ALLOWED_ABSENT.get(k, {})
            for src in allowed.values():
                self.assertTrue(str(src).strip(), (k, "an allowed absence names its source"))
            missing = [x for x in base.split("\n") if x.strip() and x not in have and x not in allowed]
            self.assertEqual(missing, [], k)

    def test_twin_flames_on_a_boar_is_two_casts(self):
        # Twin Flames: "Choose up to two enemies. Deal 2 damage to each of them." A 6-hp Cursehost Boar takes two casts
        # (Polinore's Dual Spell, 3 each with Empower Spell), never one
        text = (HERE / "DECKS_COMMUNITY.md").read_text(encoding="utf-8")
        lines = [x for x in text.split("\n") if "Twin Flames" in x and "Boar" in x]
        self.assertGreaterEqual(len(lines), 2)
        for x in lines:
            self.assertIn("Dual Spell", x, x[:80])
            self.assertNotIn("Twin Flames kills", x, x[:80])

    def test_the_jonru_opener_follows_the_phase_order(self):
        # Refresh, Deploy, Action (HANDBOOK.md): Salvage, a channel cast in the Action phase, comes after the Deploy
        line = next(x for x in (HERE / "DECKS_COMMUNITY.md").read_text(encoding="utf-8").split("\n") if "opener" in x)
        self.assertIn("round 1 Salvage", line)
        self.assertIn("from round 2", line)

    def test_only_seeker_sections_besides_the_list_advice(self):
        released = sections((HERE / "DECKS.md").read_text(encoding="utf-8"))
        community = sections((HERE / "DECKS_COMMUNITY.md").read_text(encoding="utf-8"))
        self.assertEqual(sorted(k for k in community if k not in released), ["list advice"])


# ------------------------------------------------------------------------------------------------- 4. per seat


class Sess:
    def __init__(self):
        self.core = Core(Fake([]))

    def _trail(self, *_a):
        pass


class Game:
    seat_switches = None


class TestSeatSwitches(EnvCase):
    def test_seat_switches(self):
        sw = T.seat_switches(True, False, False, "none", "none", "none", guide_seat="none", community_seat="p1")
        self.assertEqual(sw["player1"]["community"], "general")
        self.assertEqual(sw["player2"]["community"], "off")
        self.assertEqual(T.arm_of(sw["player1"]), "community_general")
        self.assertEqual(T.arm_of(sw["player2"]), "released")
        self.assertEqual(T.switches_line(sw), "seat switches: player1 community general, player2 none")
        sw = T.seat_switches(True, False, False, guide_seat="none", community_seat="p2", community_mode="seeker")
        self.assertEqual((sw["player1"]["community"], sw["player2"]["community"]), ("off", "seeker"))
        self.assertEqual(T.arm_of(sw["player2"]), "community_seeker")
        both = T.seat_switches(True, False, False, community_seat="both")
        self.assertEqual({s: both[s]["community"] for s in T.SEATS}, {"player1": "general", "player2": "general"})
        self.assertNotIn("community", T.seat_switches(True, False, False, guide_seat="none")["player1"])

    def test_refusals(self):
        with self.assertRaisesRegex(ValueError, "--community-seat"):
            T.seat_switches(False, False, False, community_seat="p1")
        with self.assertRaisesRegex(ValueError, "takes one of"):
            T.seat_switches(True, False, False, community_seat="player1")
        with self.assertRaisesRegex(ValueError, "--community-mode"):
            T.seat_switches(True, False, False, community_seat="p1", community_mode="all")
        with self.assertRaisesRegex(ValueError, "--community-seat"):
            T.seat_switches(True, False, False, community_mode="seeker")

    def test_each_seat_reads_its_own(self):
        sessions = {s: Sess() for s in T.SEATS}
        game = Game()
        sw = T.seat_switches(True, False, False, guide_seat="none", community_seat="p2")
        T.apply_seat_switches(game, sessions, sw)
        self.assertEqual(sessions["player1"].core.community_switch, "off")
        self.assertEqual(sessions["player2"].core.community_switch, "general")
        self.assertEqual(sessions["player2"].seat_kw.get("community"), "general")
        self.assertEqual(game.seat_switches["player2"]["arm"], "community_general")
        p1, p2 = sessions["player1"].core.handbook("griza"), sessions["player2"].core.handbook("griza")
        self.assertNotIn(HEAD, p1)
        self.assertIn(HEAD, p2)
        self.assertEqual(p1, C.handbook_text("griza", plan=False, lessons=False, tuned=False, community="off"))
        self.assertEqual(p2, C.handbook_text("griza", plan=False, lessons=False, tuned=False, community="general"))
        # the host's env does not reach a seat with its own switch
        os.environ["AGENT_BRIDGE_COMMUNITY"] = "general"
        self.assertNotIn(HEAD, sessions["player1"].core.handbook("griza"))

    def test_the_core(self):
        c = Core(Fake([]))
        self.assertIsNone(c.community_switch)
        self.assertNotIn("community", C.seat_handbook_kw(c))
        c.set_seat_switches(False, False, lookups=False, community="seeker")
        self.assertEqual(C.seat_handbook_kw(c)["community"], "seeker")
        self.assertIn("community_switch", Core.KEEP_ACROSS_GAMES)

    def test_the_plan_copy_check_reads_the_same_text(self):
        self.fixture()
        c = Core(Fake([]))
        c.my_seeker = "griza"
        ctx = c._plan_ctx()
        self.assertNotIn(HEAD, ctx["handbook_text"])
        self.assertEqual(ctx["handbook_text"], raw_handbook())
        c.set_seat_switches(False, False, lookups=False, community="seeker")
        ctx = c._plan_ctx()
        self.assertIn(HEAD, ctx["handbook_text"])
        self.assertIn("GRIZA COMMUNITY GUIDE", ctx["guide_text"])


class TestServe(EnvCase):
    def serve(self, *extra, tmp):
        argv = ["--token-file", str(Path(tmp) / "tok"), "serve", *extra]
        with (
            mock.patch.object(cli, "two_seat_sessions", side_effect=RuntimeError("no game")),
            mock.patch.object(cli, "Session", side_effect=RuntimeError("a single-seat host")),
            mock.patch.object(cli, "make_httpd", side_effect=RuntimeError("no listener")),
            contextlib.redirect_stdout(io.TextIOWrapper(io.BytesIO(), encoding="utf-8")),
        ):
            cli.main(argv)

    def test_the_seat_options(self):
        with tempfile.TemporaryDirectory() as tmp:
            with mock.patch.object(cli, "seat_switches", wraps=T.seat_switches) as sw, self.assertRaises(RuntimeError):
                self.serve("--two-seats", "--community-seat", "p2", "--community-mode", "seeker", tmp=tmp)
            self.assertEqual(sw.call_args.kwargs.get("community_seat"), "p2")
            self.assertEqual(sw.call_args.kwargs.get("community_mode"), "seeker")
            with self.assertRaises(SystemExit) as e:
                self.serve("--community-seat", "p1", tmp=tmp)
            self.assertIn("--community-seat", str(e.exception.code))
        out = io.StringIO()
        with contextlib.redirect_stdout(out), self.assertRaises(SystemExit):
            cli.main(["serve", "--help"])
        self.assertNotIn("--community", out.getvalue())

    def test_the_host_option(self):
        with tempfile.TemporaryDirectory() as tmp:
            with self.assertRaises(RuntimeError):
                self.serve(tmp=tmp)
            self.assertNotIn("AGENT_BRIDGE_COMMUNITY", os.environ)
            with self.assertRaises(RuntimeError):
                self.serve("--community", "general", tmp=tmp)
            self.assertEqual(os.environ.get("AGENT_BRIDGE_COMMUNITY"), "general")
        self.assertEqual(C.community_mode(), "general")

    def test_mcp_server_option(self):
        import mcp_server

        with (
            mock.patch.object(mcp_server, "Server") as srv,
            mock.patch.object(mcp_server.sys, "stdout"),
            mock.patch.object(mcp_server.sys, "stdin"),
        ):
            mcp_server.main([])
            self.assertNotIn("AGENT_BRIDGE_COMMUNITY", os.environ)
            mcp_server.main(["--community", "seeker"])
            self.assertEqual(os.environ.get("AGENT_BRIDGE_COMMUNITY"), "seeker")
            mcp_server.main(["--community=general"])
            self.assertEqual(os.environ.get("AGENT_BRIDGE_COMMUNITY"), "general")
        self.assertEqual(srv.call_count, 3)

    def test_the_mcp_handbook_resource(self):
        import mcp_server

        os.environ["AGENT_BRIDGE_COMMUNITY"] = "general"
        text = mcp_server.handbook_file_text(raw_handbook())
        self.assertIn(HEAD, text)
        for old, new in C.community_parts()[1]:
            self.assertIn(new, text)
            self.assertNotIn(old, text)


# --------------------------------------------------------------------------------------------- 5. eval_pairs

ROW = {"index": 0, "p1": "sigrith", "p2": "griza", "seed": 9501, "plan_seat": "p2"}
COMMUNITY_SEAT = "--community-seat"


def flag(args: list, name: str):
    return args[args.index(name) + 1] if name in args else None


def seat_switches_of(args: list) -> dict:
    """The two seats' switches a host started with these arguments would give (cli.serve's call)."""
    return T.seat_switches(
        True,
        False,
        False,
        flag(args, "--game-plan-seat"),
        flag(args, "--lessons-seat"),
        flag(args, "--lookups-seat"),
        guide_seat=flag(args, "--guide-seat"),
        community_seat=flag(args, "--community-seat"),
        community_mode=flag(args, "--community-mode"),
    )


class TestArms(EnvCase):
    def test_serve_args(self):
        for arm, mode, word in (("community_general", "general", "cgr"), ("community_seeker", "seeker", "csr")):
            a = E.serve_args(dict(ROW, arm=arm, against="released"), **KW)
            lab = f"000_sigrith_griza_s9501_{word}p2"
            self.assertEqual(
                a,
                ["--port", "9900", "--token-file", str(Path("T") / f"token_{lab}"), "serve", "--two-seats",
                 "--p1-seeker", "sigrith", "--p2-seeker", "griza", "--seed", "9501", "--game-plan-seat", "none",
                 "--lessons-seat", "none", "--lookups-seat", "none", "--guide-seat", "both", COMMUNITY_SEAT, "p2",
                 "--community-mode", mode, "--workdir", str(Path("W") / lab)],
            )  # fmt: skip
            self.assertEqual(E.arm_pairing(arm, "released"), f"{arm}_vs_released")
            with self.assertRaises(ValueError):
                E.arm_pairing(arm, "control")
            with self.assertRaisesRegex(ValueError, "--notes-file"):
                E.serve_args(dict(ROW, arm=arm, against="released"), notes_file="N", **KW)

    def test_the_untreated_seat_reads_todays_default(self):
        """Today's player default: tuned guide on, plan, notes and lookups off; every env switch unset, headless."""
        self.fixture()  # the Seeker sections: a fixture (the real DECKS_COMMUNITY.md is another file's work)
        for arm in ("community_general", "community_seeker"):
            for row in (ROW, dict(ROW, plan_seat="p1")):
                args = E.serve_args(dict(row, arm=arm, against="released"), **KW)
                sw = seat_switches_of(args)
                treated = E.SEAT_OF[row["plan_seat"]]
                other = "player1" if treated == "player2" else "player2"
                self.assertEqual(T.arm_of(sw[other]), "released")
                self.assertEqual(T.arm_of(sw[treated]), arm)
                g = {"args": args, "seekers": {"player1": "sigrith", "player2": "griza"}}
                # S300 (item 8): the eval seats run with their own lookups switch off (`--lookups-seat`), so their
                # handbook leaves out `threats` / `combos` (refused for them)
                lk = {"lookups": sw[other]["lookups"]} if "lookups" in sw[other] else {}
                default = C.handbook_text(g["seekers"][other], live=False, **lk)
                self.assertNotIn(HEAD, default)
                self.assertIn(POWER, default)
                self.assertEqual(E.seat_handbook(g, other), default, (arm, other))
                hb = E.seat_handbook(g, treated)
                self.assertIn(HEAD, hb)
                self.assertNotIn(C.LOOKUPS_HELP_HEAD, hb)
                lk = {"lookups": sw[treated]["lookups"]} if "lookups" in sw[treated] else {}
                self.assertEqual(
                    hb, C.handbook_text(g["seekers"][treated], live=False, community=arm.split("_")[1], **lk)
                )
                if g["seekers"][treated] == "griza" and arm == "community_seeker":
                    self.assertIn("GRIZA COMMUNITY GUIDE", hb)
                else:
                    self.assertIn(POWER, hb, "the tuned guide, today's default")

    def test_seat_handbook_is_the_servers(self):
        """seat_handbook builds what a real Core with these switches returns (core.Core.handbook)."""
        args = E.serve_args(dict(ROW, arm="community_general", against="released"), **KW)
        sw = seat_switches_of(args)
        g = {"args": args, "seekers": {"player1": "sigrith", "player2": "griza"}}
        for s in T.SEATS:
            c = Core(Fake([]), two_seat=True)
            w = sw[s]
            c.set_seat_switches(
                w["game_plan"],
                w["lessons"],
                lookups=w.get("lookups"),
                guide=w.get("guide"),
                community=w.get("community"),
            )
            self.assertEqual(E.seat_handbook(g, s), c.handbook(g["seekers"][s]), s)
        # this process's environment does not leak in
        os.environ["AGENT_BRIDGE_COMMUNITY"] = "seeker"
        os.environ["AGENT_BRIDGE_TUNED_GUIDES"] = "0"
        self.assertEqual(E.seat_handbook(g, "player2"), c.handbook("griza"))
        os.environ["AGENT_BRIDGE_LOOKUPS"] = "1"
        self.assertNotIn(C.LOOKUPS_HELP_HEAD, E.seat_handbook(g, "player1"), "the server is started without --lookups")
        self.assertEqual(os.environ.get("AGENT_BRIDGE_COMMUNITY"), "seeker", "the caller's environment is restored")

    def test_released_guides_flag_reaches_the_handbook(self):
        args = E.serve_args(dict(ROW, arm="notes", against="control"), notes_file="N", **KW)
        self.assertIn("--released-guides", args)
        g = {"args": args, "seekers": {"player1": "sigrith", "player2": "griza"}}
        self.assertNotIn(POWER, E.seat_handbook(g, "player2"))
        self.assertIn("lessons", E.seat_handbook(g, "player1" if ROW["plan_seat"] == "p1" else "player2").lower())

    def test_manifest_and_briefs(self):
        for arm, word in (("community_general", "cgr"), ("community_seeker", "csr")):
            man = E.manifest(E.design([("sigrith", "griza")], 1, seed=9501), None, arm=arm, against="released", **KW)
            g = man["games"][0]
            self.assertEqual(g["seat_arms"], {"player1": arm, "player2": "released"})
            self.assertEqual(g["arm_pairing"], f"{arm}_vs_released")
            self.assertTrue(g["label"].endswith(f"_{word}p1"))
            self.assertIn(arm, man["design"]["arm"])
            for s in ("player1", "player2"):
                self.assertEqual(g["handbooks"][s], E.handbook_facts(E.seat_handbook(g, s)))
            t, r = E.brief_text(g, "player1"), E.brief_text(g, "player2")
            for b in (t, r):
                for cmd in ("`threats`", "`combos`", "`plan`", "`lessons`"):
                    self.assertNotIn(cmd, b, (arm, cmd))
            self.assertNotIn("notes_sha", g)
            self.assertTrue(E._treated({"arm": arm}))
            self.assertEqual(E.word_of(f"000_sigrith_griza_s9501_{word}p1"), word)
            self.assertEqual(E.pair_of(f"sigrith_griza_s9501_{word}p2"), "sigrith_griza_s9501")

    def test_a_brief_carries_its_handbook(self):
        man = E.manifest(E.design([("sigrith", "griza")], 1, seed=9501), None, arm="tuned", against="released",
                         notes_file="N", **KW)  # fmt: skip
        g = man["games"][0]
        hb = E.seat_handbook(g, "player2")
        plain, full = E.brief_text(g, "player2"), E.brief_text(g, "player2", handbook=hb)
        self.assertIsNone(E.embedded_handbook(plain))
        self.assertEqual(E.embedded_handbook(full), hb)
        self.assertIn("you do not need to run `handbook` at the start", full)
        self.assertNotIn("run `handbook` once", full)
        self.assertIn("run `handbook` once", plain)
        self.assertTrue(full.startswith(plain.split("First step:")[0]))

    def test_design_writes_briefs_with_handbooks_and_analyze_checks_them(self):
        import json

        from test_s323_tuned_guide import run

        with tempfile.TemporaryDirectory() as td:
            mf = Path(td) / "m.json"
            argv = ["design", "sigrith:griza", "--seeds", "1", "--seed", "9601", "--arm", "community_general",
                    "--against", "released", "--token-dir", str(Path(td) / "tokens"),
                    "--workdir-base", str(Path(td) / "games"), "--brief-dir", str(Path(td) / "briefs"),
                    "--manifest", str(mf)]  # fmt: skip
            rc, out, err = run(argv)
            self.assertEqual(rc, 0, err)
            self.assertIn("community_general_vs_released", out)
            man = json.loads(mf.read_text(encoding="utf-8"))
            self.assertEqual(len(man["games"]), 2)
            for g in man["games"]:
                self.assertIn("--community-seat", g["args"])
                for s in ("player1", "player2"):
                    brief = Path(g["briefs"][s]).read_text(encoding="utf-8")
                    self.assertEqual(E.handbook_facts(E.embedded_handbook(brief)), g["handbooks"][s])
            # one game mined, its treated seat with a reply over 30,000 characters
            a = man["games"][0]
            mined = []
            for seat in ("player1", "player2"):
                treated = seat == a["plan_seat"]
                mined.append({"game": f"{a['label']}/{seat}", "seat": seat, "through": {"result": "win"},
                              "scalars": {"mean_lead_r2_on": 1 if treated else -1},
                              "connector": {"replies_over_30000": 1, "largest_reply": 31_000} if treated
                              else {"replies_over_30000": 0, "largest_reply": 900}})  # fmt: skip
            mp = Path(td) / "mined.json"
            mp.write_text(json.dumps({"games": mined}), encoding="utf-8")
            rc, out, err = run(["analyze", str(mp), "--manifest", str(mf), "--json"])
            self.assertEqual(rc, 0, err)
            rows = {(r["label"], r["seat"]): r for r in json.loads(out)["delivery"]}
            r = rows[(a["label"], a["plan_seat"])]
            self.assertTrue(r["embedded"] and r["matches_design"] and r["matches_server"])
            self.assertEqual((r["replies_over_30000"], r["largest_reply"]), (1, 31_000))
            b = man["games"][1]
            self.assertFalse(rows[(b["label"], "player1")]["mined"])
            # a brief without its handbook is reported
            Path(b["briefs"]["player2"]).write_text("no handbook here\n", encoding="utf-8")
            rc, out, err = run(["analyze", str(mp), "--manifest", str(mf)])
            self.assertEqual(rc, 0, err)
            self.assertIn("handbook NOT embedded", out)
            self.assertIn("replies over 30,000: 1, largest 31000", out)
            # notes are refused for these arms
            nf = Path(td) / "notes.json"
            nf.write_text("{}", encoding="utf-8")
            rc, _out, err = run([*argv[:-1], str(Path(td) / "m2.json"), "--notes-file", str(nf)])
            self.assertEqual(rc, 2)
            self.assertIn("--notes-file", err)

    def test_old_arms_briefs_change_only_by_the_handbook(self):
        man = E.manifest(E.design([("auric", "sigrith")], 1, seed=4002), "L", **KW)
        g = man["games"][0]
        for s in ("player1", "player2"):
            plain = E.brief_text(g, s)
            full = E.brief_text(g, s, handbook=E.seat_handbook(g, s))
            self.assertEqual(plain.split("First step:")[0], full.split("First step:")[0])
            self.assertEqual(plain.split("Hard rules:")[1], full.split("Hard rules:")[1].split(E.HANDBOOK_HEAD)[0][:-1])


class TestMineReplies(unittest.TestCase):
    def test_reply_sizes(self):
        import mine_games as MG

        class G:
            trail = [{"kind": "wait_for_turn", "reply": "x" * 30_001}, {"kind": "act", "reply": "y" * 120},
                     {"kind": "seat_switches", "reply": ""}, {"kind": "state", "reply": "z" * 30_000}]  # fmt: skip

        with (
            mock.patch.object(MG, "_plan_events", return_value=[]),
            mock.patch.object(MG, "note_uptake", return_value=([], {})),
        ):
            c = MG.connector_measures(G(), {})
        self.assertEqual(c["replies_over_30000"], 1)
        self.assertEqual(c["largest_reply"], 30_001)


# ------------------------------------------------------------------------------------------------- 6. the size

# The 29,000 margin of test_s292_handbook exists only because the test pilots read replies through Claude Code's Bash
# tool, which keeps an output over 30,000 characters in a file: a limit of the test setup, which must not shape the
# community content (owner, 2026-12-26). With a community mode on, only a loose sanity bound; the delivery check
# (eval_pairs `analyze`) reports any reply over 30,000 characters instead.
SANITY_BOUND = 40_000


def over_bound(mode: str) -> list:
    os.environ["AGENT_BRIDGE_COMMUNITY"] = mode
    over = []
    for k in SEEKERS:
        for live in (False, True):
            for plan, lessons in ((False, False), (True, False), (False, True), (True, True)):
                for lookups in (False, True):
                    n = len(C.handbook_text(k, strategy=False, plan=plan, lessons=lessons, live=live, lookups=lookups))
                    if n >= SANITY_BOUND:
                        over.append(f"{mode} {k} live={live} plan={plan} lessons={lessons} lookups={lookups}: {n}")
    return over


class TestSize(EnvCase):
    def test_a_sanity_bound_with_a_mode_on(self):
        self.assertEqual(over_bound("general"), [])
        self.assertEqual(over_bound("seeker"), [])
        self.fixture()
        self.assertEqual(over_bound("seeker"), [])


# -------------------------------------------------------------------------------------------------- 7. bundle


class TestBundle(unittest.TestCase):
    def test_the_files_ship(self):
        names = [dst for _, dst in B.staged_files()]
        self.assertIn("scripts/agent_bridge/HANDBOOK_COMMUNITY.md", names)
        dc = "scripts/agent_bridge/DECKS_COMMUNITY.md"
        self.assertEqual(dc in names, (REPO / dc).is_file())
        self.assertIn(dc, B.OPTIONAL_FILES)

    def test_an_optional_file_missing_is_no_error(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for rel in [*(s for s, _d in B.PACKAGING_FILES), *B.SERVER_FILES, *B.SERVER_EXTRA]:
                (root / rel).parent.mkdir(parents=True, exist_ok=True)
                (root / rel).write_text("x", encoding="utf-8")
            for folder, _pat in B.SERVER_DIRS:
                (root / folder).mkdir(parents=True, exist_ok=True)
            names = [d for _s, d in B.staged_files(root)]
            self.assertNotIn("scripts/agent_bridge/DECKS_COMMUNITY.md", names)
            (root / "scripts/agent_bridge/DECKS_COMMUNITY.md").write_text("## griza\n", encoding="utf-8")
            names = [d for _s, d in B.staged_files(root)]
            self.assertIn("scripts/agent_bridge/DECKS_COMMUNITY.md", names)


if __name__ == "__main__":
    unittest.main()
