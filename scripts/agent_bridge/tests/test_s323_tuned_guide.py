"""S323 (step 9): the tuned deck guide arm; since 2026-12-26 the default for every seat.

1. DECKS_TUNED.md: the released sections of eight Seekers, each with a "Signature combos (suggestions: how to carry them
   out; ...)" block; nothing else.
2. The tuned guide is the default (handbook, the plan's copy check, the MCP decks resource); the off switch
   AGENT_BRIDGE_TUNED_GUIDES=0 (`serve --released-guides`, `mcp_server.py --released-guides`) gives the released text
   byte for byte. `serve --two-seats --guide-seat p1|p2|both|none`: the seat named reads its Seeker's section from
   DECKS_TUNED.md, the other the released one; none: both released.
3. The notes' board conditions for the three measured lessons (claim reach of a melee and a ranged unit, a melee
   carrier offered a charge from 6 in or more, the melee Seeker offered a charge).
4. eval_pairs: `design --arm tuned --against released` with one seed per pairing (`--seed-stride`), labels
   tvrp1 / tvrp2, briefs, `analyze` with the mechanism counts.
5. mine_games: the per-seat mechanism counts from the match recorder's rows.

    python -m unittest scripts.agent_bridge.tests.test_s323_tuned_guide
"""

from __future__ import annotations

import contextlib
import io
import json
import os
import re
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import cli  # noqa: E402
import core as C  # noqa: E402
import eval_pairs as E  # noqa: E402
import mine_games as MG  # noqa: E402
import notes_view as NV  # noqa: E402
import two_seats as T  # noqa: E402
from core import Core  # noqa: E402
from test_core import Fake  # noqa: E402
from test_game_plan import clean_env  # noqa: E402
from test_s298_notes_wiring import note, store  # noqa: E402
from test_s300_notes_store import _rec, _unit, _view  # noqa: E402

KW = {"token_dir": "T", "workdir_base": "W"}
TUNED_KEYS = ("griza", "jonru", "liena", "londriel", "nartak", "sigrith", "thundersteps", "vorendal")
# the tuned block's heading (the released section has a "Combos (AP / echo costs ...)" block of its own)
POWER = "Signature combos ("
TUNED_ON = {"game_plan": False, "lessons": True, "lookups": False, "guide": True}
RELEASED = {"game_plan": False, "lessons": False, "lookups": False, "guide": False}


def sections(text: str) -> dict:
    out = {}
    for p in re.split(r"(?m)^(?=## )", text):
        if p.startswith("## "):
            out[p.split("\n", 1)[0][3:].strip().lower()] = p
    return out


def run(argv) -> tuple[int, str, str]:
    out, err = io.TextIOWrapper(io.BytesIO(), encoding="utf-8"), io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
        rc = E.main(argv)
    out.seek(0)
    return rc, out.read(), err.getvalue()


class EnvCase(unittest.TestCase):
    def setUp(self):
        self._env = mock.patch.dict(os.environ, {})
        self._env.start()
        clean_env()

    def tearDown(self):
        self._env.stop()


# ------------------------------------------------------------------------------------------------ 1. the file


class TestTunedFile(unittest.TestCase):
    def setUp(self):
        self.tuned = sections((HERE / "DECKS_TUNED.md").read_text(encoding="utf-8"))
        self.released = sections((HERE / "DECKS.md").read_text(encoding="utf-8"))

    def test_only_the_four_seekers_with_the_released_text_first(self):
        self.assertEqual(sorted(self.tuned), list(TUNED_KEYS))
        for k in TUNED_KEYS:
            self.assertTrue(self.tuned[k].startswith(self.released[k].rstrip("\n") + "\n\n" + POWER), k)

    def test_entries_are_short_facts_with_a_preference(self):
        for k in TUNED_KEYS:
            block = self.tuned[k].split(POWER, 1)[1]
            entries = [x[2:] for x in block.split("\n") if x.startswith("- ")]
            self.assertTrue(entries, k)
            for e in entries:
                self.assertLessEqual(len(e), 600, e[:40])
                # facts and a suggestion how, never an order
                self.assertNotRegex(e, r"(?:^|[.;:] )(?:Do not|Don't|Always|Never|Hold|Keep|Cast|Play|Use) ", e[:40])
            self.assertIn("suggestions", block.split("\n", 1)[0], k)
            self.assertIn("How: ", block, k)
        self.assertIn("Not possible: charging the enemy she is engaged with", self.tuned["nartak"])

    def test_no_unclear_rule_is_quoted(self):
        text = "\n".join(self.tuned[k].split(POWER, 1)[1] for k in TUNED_KEYS)
        self.assertIn("Liastrum Mindcage (2) on Experiment 2", self.tuned["jonru"])
        for unclear in ("previous round", "For Hate's Sake", "Phasing", "Graft"):
            self.assertNotIn(unclear, text)


# ------------------------------------------------------------------------------------------- 2. the handbook


def released_handbook(key: str, live: bool = False) -> str:
    """The handbook as the released connector built it: HANDBOOK.md and the Seeker's DECKS.md section (the switches
    off), written out here so the off switch is checked against the released file itself."""
    hb = C._drop_live_only((HERE / "HANDBOOK.md").read_text(encoding="utf-8"), live)
    return hb + "\n\n" + sections((HERE / "DECKS.md").read_text(encoding="utf-8"))[key]


class TestHandbook(EnvCase):
    def test_default_reads_the_tuned_section(self):
        self.assertTrue(C.tuned_guides_on())
        for k in TUNED_KEYS:
            hb = C.handbook_text(k, strategy=False, live=False)
            self.assertIn(POWER, hb, k)
            self.assertEqual(hb, C.handbook_text(k, strategy=False, live=False, tuned=True), k)
            self.assertLess(len(hb), 40_000)  # test_s292_handbook.REPLY_CAP
            self.assertIn(POWER, C._deck_guide(k))
            self.assertNotIn(POWER, C._deck_guide(k, tuned=False))
        # a Seeker the tuned file does not hold: its DECKS.md section, as released
        for k in ("auric", "morrida"):
            self.assertEqual(C.handbook_text(k, strategy=False, live=False), released_handbook(k), k)
            self.assertEqual(C._deck_guide(k), C._deck_guide(k, tuned=False), k)

    def test_the_off_switch_is_the_released_text_byte_for_byte(self):
        os.environ["AGENT_BRIDGE_TUNED_GUIDES"] = "0"
        self.assertFalse(C.tuned_guides_on())
        for k in (*TUNED_KEYS, "auric"):
            base = C.handbook_text(k, strategy=False, live=False)
            self.assertEqual(base, released_handbook(k), k)
            self.assertNotIn(POWER, base)
            self.assertEqual(C.handbook_text(k, strategy=False, live=False, tuned=False), base)
            # a seat's own switch wins over the host's
            self.assertEqual(C.handbook_text(k, strategy=False, live=False, tuned=True) != base, k in TUNED_KEYS, k)
        # any other value leaves the switch on
        for v in ("1", "", "off"):
            os.environ["AGENT_BRIDGE_TUNED_GUIDES"] = v
            self.assertTrue(C.tuned_guides_on(), v)

    def test_the_decks_resource(self):
        released = (HERE / "DECKS.md").read_text(encoding="utf-8")
        tuned = sections((HERE / "DECKS_TUNED.md").read_text(encoding="utf-8"))
        on = C.decks_text()
        self.assertEqual(sections(on).keys(), sections(released).keys(), "every Seeker once, in the same order")
        for k, p in sections(on).items():
            self.assertEqual(p.rstrip("\n"), (tuned.get(k) or sections(released)[k]).rstrip("\n"), k)
        os.environ["AGENT_BRIDGE_TUNED_GUIDES"] = "0"
        self.assertEqual(C.decks_text(), released)

    def test_the_seat_switch(self):
        c = Core(Fake([]))
        self.assertIsNone(c.guide_switch)
        c.set_seat_switches(False, True, lookups=False)
        self.assertNotIn("tuned", C.seat_handbook_kw(c), "no --guide-seat: the host's switch")
        self.assertIn(POWER, c.handbook("nartak"), "the host's switch: on by default")
        c.set_seat_switches(False, True, lookups=False, guide=True)
        self.assertIs(C.seat_handbook_kw(c)["tuned"], True)
        self.assertIn(POWER, c.handbook("nartak"))
        other = Core(Fake([]))
        other.set_seat_switches(False, False, lookups=False, guide=False)
        self.assertNotIn(POWER, other.handbook("nartak"))
        self.assertEqual(
            other.handbook("nartak"), C.handbook_text("nartak", plan=False, lessons=False, lookups=False, tuned=False)
        )
        self.assertIn("guide_switch", Core.KEEP_ACROSS_GAMES)

    def test_the_plan_copy_check_reads_the_same_guide(self):
        c = Core(Fake([]))
        c.my_seeker = "griza"
        self.assertIn(POWER, c._plan_ctx()["guide_text"], "the default: the tuned guide")
        os.environ["AGENT_BRIDGE_TUNED_GUIDES"] = "0"
        self.assertNotIn(POWER, c._plan_ctx()["guide_text"], "the off switch")
        c.set_seat_switches(False, False, lookups=False, guide=True)
        self.assertIn(POWER, c._plan_ctx()["guide_text"], "the seat's own switch wins")
        c.guide_switch = False
        os.environ.pop("AGENT_BRIDGE_TUNED_GUIDES")
        self.assertNotIn(POWER, c._plan_ctx()["guide_text"])


class TestSeatSwitches(EnvCase):
    def test_guide_seat(self):
        self.assertIsNone(T.seat_switches(True, False, False))
        sw = T.seat_switches(True, False, False, "none", "p1", "none", guide_seat="p1")
        self.assertEqual(sw, {"player1": TUNED_ON, "player2": RELEASED})
        self.assertEqual(T.arm_of(sw["player1"]), "tuned")
        self.assertEqual(T.arm_of(sw["player2"]), "released")
        self.assertEqual(T.switches_line(sw), "seat switches: player1 lessons + tuned guide, player2 none")
        # without the guide key: as before
        self.assertNotIn("guide", T.seat_switches(True, False, False, "none", "p1", "none")["player1"])
        with self.assertRaisesRegex(ValueError, "--guide-seat"):
            T.seat_switches(False, False, False, guide_seat="p1")
        with self.assertRaisesRegex(ValueError, "takes one of"):
            T.seat_switches(True, False, False, guide_seat="player1")

    def test_guide_seat_none_and_both(self):
        none = T.seat_switches(True, False, False, guide_seat="none")
        self.assertEqual({s: none[s]["guide"] for s in T.SEATS}, {"player1": False, "player2": False})
        both = T.seat_switches(True, False, False, guide_seat="both")
        self.assertEqual({s: both[s]["guide"] for s in T.SEATS}, {"player1": True, "player2": True})

    def test_guide_seat_none_reads_released_on_both_seats(self):
        class Sess:
            def __init__(self):
                self.core = Core(Fake([]))

            def _trail(self, *_a):
                pass

        class Game:
            seat_switches = None

        for guide_seat, want in (("none", False), ("both", True), ("p2", None)):
            sessions = {s: Sess() for s in T.SEATS}
            T.apply_seat_switches(Game(), sessions, T.seat_switches(True, False, False, guide_seat=guide_seat))
            for s, k in (("player1", "sigrith"), ("player2", "griza")):
                hb = sessions[s].core.handbook(k)
                on = want if want is not None else s == "player2"
                self.assertEqual(POWER in hb, on, (guide_seat, s))
                self.assertEqual(POWER in sessions[s].core.handbook("jonru"), on, "an enemy's handbook too")
                self.assertEqual(hb, C.handbook_text(k, plan=False, lessons=False, tuned=on))

    def test_apply_gives_each_core_its_guide(self):
        class Sess:
            def __init__(self):
                self.core = Core(Fake([]))

            def _trail(self, *_a):
                pass

        class Game:
            seat_switches = None

        sessions = {s: Sess() for s in T.SEATS}
        game = Game()
        T.apply_seat_switches(game, sessions, {"player1": TUNED_ON, "player2": RELEASED})
        self.assertIs(sessions["player1"].core.guide_switch, True)
        self.assertIs(sessions["player2"].core.guide_switch, False)
        self.assertIs(sessions["player1"].seat_kw.get("tuned"), True)
        self.assertEqual(game.seat_switches["player1"]["arm"], "tuned")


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

    def test_the_option_is_parsed_and_hidden(self):
        with tempfile.TemporaryDirectory() as tmp:
            with mock.patch.object(cli, "seat_switches", wraps=T.seat_switches) as sw, self.assertRaises(RuntimeError):
                self.serve("--two-seats", "--lookups-seat", "none", "--guide-seat", "p2", tmp=tmp)
            self.assertEqual(sw.call_args.kwargs.get("guide_seat"), "p2")
            with self.assertRaises(SystemExit) as e:
                self.serve("--guide-seat", "p1", tmp=tmp)
            self.assertIn("--guide-seat", str(e.exception.code))
        out = io.StringIO()
        with contextlib.redirect_stdout(out), self.assertRaises(SystemExit):
            cli.main(["serve", "--help"])
        self.assertNotIn("--guide-seat", out.getvalue())
        self.assertNotIn("--released-guides", out.getvalue())

    def test_released_guides_flag(self):
        with tempfile.TemporaryDirectory() as tmp:
            with self.assertRaises(RuntimeError):
                self.serve(tmp=tmp)
            self.assertNotIn("AGENT_BRIDGE_TUNED_GUIDES", os.environ, "no flag: the default (on)")
            with self.assertRaises(RuntimeError):
                self.serve("--released-guides", tmp=tmp)
            self.assertEqual(os.environ.get("AGENT_BRIDGE_TUNED_GUIDES"), "0")
        self.assertFalse(C.tuned_guides_on())
        self.assertEqual(C.handbook_text("sigrith", strategy=False, live=False), released_handbook("sigrith"))

    def test_mcp_server_flag(self):
        import mcp_server

        with (
            mock.patch.object(mcp_server, "Server") as srv,
            mock.patch.object(mcp_server.sys, "stdout"),
            mock.patch.object(mcp_server.sys, "stdin"),
        ):
            mcp_server.main([])
            self.assertNotIn("AGENT_BRIDGE_TUNED_GUIDES", os.environ)
            mcp_server.main(["--released-guides"])
        self.assertEqual(os.environ.get("AGENT_BRIDGE_TUNED_GUIDES"), "0")
        self.assertEqual(srv.call_count, 2)


# ------------------------------------------------------------------------------------------ 3. the conditions


def unit(uid, rng=0, x=0.0, z=0.0, **kw):
    return {"id": uid, "mine": uid.startswith("M"), "card": "C", "hp": 10, "max_hp": 10, "rng": rng, "x": x, "z": z,
            **kw}  # fmt: skip


def board(units, husks=()):
    return {"round": 3, "phase": "action", "me": {"echo": 0, "hand": []}, "opp": {}, "units": units,
            "husks": list(husks)}  # fmt: skip


def charge_menu(unit_id, x, z):
    return {"type": "action_choose_action", "unit": unit_id, "unit_mine": True,
            "options": [{"code": "1", "kind": "charge", "target": "E1", "x": x, "z": z},
                        {"code": "2", "kind": "end"}]}  # fmt: skip


class TestConditions(unittest.TestCase):
    def test_known_and_worded(self):
        for t in ("claim_reach_melee_and_ranged", "active_melee_carrier_charge_6in", "active_melee_seeker_charge"):
            self.assertTrue(NV.cond_known(t), t)
            self.assertNotEqual(NV.cond_text(t), t)

    def test_claim_reach_melee_and_ranged(self):
        h = {"id": "husk_1", "used": False, "mine": ["M1"], "could_mine": ["M2"]}
        both = board([unit("M1", 0), unit("M2", 8), unit("E1")], [h])
        self.assertIn("claim_reach_melee_and_ranged", NV.board_tags(both))
        melee_only = board([unit("M1", 0), unit("M2", 0)], [h])
        self.assertNotIn("claim_reach_melee_and_ranged", NV.board_tags(melee_only))
        used = board([unit("M1", 0), unit("M2", 8)], [dict(h, used=True)])
        self.assertNotIn("claim_reach_melee_and_ranged", NV.board_tags(used))

    def test_melee_carrier_charge_from_6_in(self):
        v = board([unit("M1", 0, carrier=True), unit("E1", 0, x=9.0)])
        self.assertIn("active_melee_carrier_charge_6in", NV.board_tags(v, charge_menu("M1", 7.0, 0.0)))
        self.assertNotIn("active_melee_carrier_charge_6in", NV.board_tags(v, charge_menu("M1", 4.0, 0.0)))
        self.assertNotIn("active_melee_carrier_charge_6in", NV.board_tags(v))
        engaged = board([unit("M1", 0, carrier=True, engaged=True), unit("E1", 0, x=9.0)])
        self.assertNotIn("active_melee_carrier_charge_6in", NV.board_tags(engaged, charge_menu("M1", 7.0, 0.0)))
        ranged = board([unit("M1", 6, carrier=True), unit("E1", 0, x=9.0)])
        self.assertNotIn("active_melee_carrier_charge_6in", NV.board_tags(ranged, charge_menu("M1", 7.0, 0.0)))
        # a melee Seeker carrying a relic gets the Seeker lesson only
        seeker = board([unit("M1", 0, carrier=True, seeker=True), unit("E1", 0, x=9.0)])
        tags = NV.board_tags(seeker, charge_menu("M1", 7.0, 0.0))
        self.assertNotIn("active_melee_carrier_charge_6in", tags)
        self.assertIn("active_melee_seeker_charge", tags)

    def test_melee_seeker_charge(self):
        v = board([unit("M1", 0, seeker=True), unit("E1", 0, x=3.0)])
        self.assertIn("active_melee_seeker_charge", NV.board_tags(v, charge_menu("M1", 2.0, 0.0)))
        no_charge = dict(charge_menu("M1", 2.0, 0.0), options=[{"code": "1", "kind": "end"}])
        self.assertNotIn("active_melee_seeker_charge", NV.board_tags(v, no_charge))
        engaged = board([unit("M1", 0, seeker=True, engaged=True), unit("E1", 0, x=3.0)])
        self.assertNotIn("active_melee_seeker_charge", NV.board_tags(engaged, charge_menu("M1", 2.0, 0.0)))


STORE9 = Path(os.environ.get("TEMP", "")) / "claude" / "5027a96b8090c445" / "0c7310fd-d241-4b92-b85b-4eba412b2f03"
STORE9 = STORE9 / "scratchpad" / "step9" / "notes_store" / "notes.json"


@unittest.skipUnless(STORE9.is_file(), "the step-9 store is local data")
class TestStep9Store(unittest.TestCase):
    def test_store_is_sound_and_short(self):
        st = json.loads(STORE9.read_text(encoding="utf-8"))
        self.assertEqual(NV.validate_store(st), [])
        self.assertEqual(len(st["notes"]), 3)
        for n in st["notes"]:
            self.assertEqual(n["origin"], "measured")
            self.assertLess(len(n["text"]), 240, n["id"])
            for t in n["when"].get("cond") or []:
                self.assertTrue(NV.cond_known(t), t)
        self.assertEqual(cli.notes_store_facts(STORE9)["live"], 3)


# -------------------------------------------------------------------------------------------- 4. eval_pairs

PAIRINGS = ("sigrith:griza", "sigrith:nartak", "sigrith:jonru", "griza:nartak", "griza:jonru", "nartak:jonru")


class TestArm(unittest.TestCase):
    ROW = {"index": 0, "p1": "sigrith", "p2": "griza", "seed": 9501, "plan_seat": "p2"}

    def test_serve_args(self):
        a = E.serve_args(dict(self.ROW, arm="tuned", against="released"), notes_file="N", **KW)
        self.assertEqual(a[a.index("--game-plan-seat") + 1], "none")
        self.assertEqual(a[a.index("--lessons-seat") + 1], "p2")
        self.assertEqual(a[a.index("--guide-seat") + 1], "p2")
        self.assertEqual(a[a.index("--lookups-seat") + 1], "none")
        self.assertEqual(a[a.index("--notes-file") + 1], "N")
        self.assertTrue(a[a.index("--workdir") + 1].endswith("_tvrp2"))
        self.assertNotIn("--released-guides", a, "both seats have their own guide switch")
        # every other arm: both seats on the released DECKS.md, said explicitly (the tuned guide is the default)
        for arm, against in (("plan", "control"), ("notes", "control"), ("plan", "notes"), ("full", "bare"),
                             ("full", "sheets")):  # fmt: skip
            o = E.serve_args(dict(self.ROW, arm=arm, against=against), notes_file="N", **KW)
            self.assertIn("--released-guides", o, (arm, against))
            self.assertNotIn("--guide-seat", o, (arm, against))
        with self.assertRaises(ValueError):
            E.serve_args(dict(self.ROW, arm="tuned", against="released"), **KW)
        with self.assertRaises(ValueError):
            E.arm_pairing("tuned", "bare")
        self.assertEqual(E.arm_pairing("tuned", "released"), "tuned_vs_released")

    def test_one_seed_per_pairing_with_stride_one(self):
        rows = E.design([E.parse_design_pairing(p) for p in PAIRINGS], 1, seed=9501, stride=1)
        self.assertEqual(len(rows), 12)
        self.assertEqual([r["seed"] for r in rows], [s for s in range(9501, 9507) for _ in (0, 1)])
        for a, b in zip(rows[::2], rows[1::2], strict=True):
            self.assertEqual((a["p1"], a["p2"], a["seed"]), (b["p1"], b["p2"], b["seed"]))
            self.assertEqual((a["plan_seat"], b["plan_seat"]), ("p1", "p2"))
        with self.assertRaises(ValueError):
            E.design([("sigrith", "griza")], 2, seed=9501, stride=1)  # two seeds of a pairing would collide

    def test_briefs_differ_only_in_the_notes(self):
        man = E.manifest(E.design([("sigrith", "griza")], 1, seed=9501), None, arm="tuned", against="released",
                         notes_file="N", **KW)  # fmt: skip
        g = man["games"][0]
        self.assertEqual(g["seat_arms"], {"player1": "tuned", "player2": "released"})
        t, r = E.brief_text(g, "player1"), E.brief_text(g, "player2")
        for b in (t, r):
            self.assertNotIn("`threats`", b)
            self.assertNotIn("`combos`", b)
            self.assertNotIn("`plan`", b)
        self.assertIn("`lessons`", t)
        self.assertNotIn("`lessons`", r)
        self.assertTrue(E._treated({"arm": "tuned"}))
        self.assertFalse(E._treated({"arm": "released"}))
        self.assertEqual(E.word_of("000_sigrith_griza_s9501_tvrp1"), "tvr")
        self.assertEqual(E.pair_of("sigrith_griza_s9501_tvrp2"), "sigrith_griza_s9501")

    def test_design_command_and_analyze(self):
        with tempfile.TemporaryDirectory() as td:
            nf = Path(td) / "notes.json"
            nf.write_text(json.dumps(store(note("m1", "A fact.", strength="strong"))), encoding="utf-8")
            mf = Path(td) / "m_tvr.json"
            argv = ["design", *PAIRINGS, "--seeds", "1", "--seed", "9501", "--seed-stride", "1", "--arm", "tuned",
                    "--against", "released", "--notes-file", str(nf), "--token-dir", str(Path(td) / "tokens"),
                    "--workdir-base", str(Path(td) / "games"), "--brief-dir", str(Path(td) / "briefs"),
                    "--manifest", str(mf)]  # fmt: skip
            rc, out, err = run(argv)
            self.assertEqual(rc, 0, err)
            man = json.loads(mf.read_text(encoding="utf-8"))
            self.assertEqual(len(man["games"]), 12)
            self.assertEqual(sorted({g["seed"] for g in man["games"]}), list(range(9501, 9507)))
            self.assertEqual({g["label"][-5:] for g in man["games"]}, {"tvrp1", "tvrp2"})
            self.assertIn("tuned_vs_released", out)
            # analyze reads the manifest: two games of one pair, the mechanism counts treated minus other
            a, b = man["games"][0], man["games"][1]
            mined = []
            for g, lead in ((a, 3), (b, -1)):
                for seat, sign in (("player1", 1), ("player2", -1)):
                    treated = seat == g["plan_seat"]
                    mech = {"seeker_charges": 2 if treated else 1, "largest_hit": 9 if treated else 6,
                            "seeker_skill:Smite": 1 if treated else 0}  # fmt: skip
                    mined.append({"game": f"{g['label']}/{seat}", "seat": seat, "through": {"result": "win"},
                                  "scalars": {"mean_lead_r2_on": sign * lead},
                                  "connector": {"notes_file_sha": g["notes_sha"]} if treated else {},
                                  "mechanism": mech})  # fmt: skip
            mp = Path(td) / "mined.json"
            mp.write_text(json.dumps({"games": mined}), encoding="utf-8")
            rc, out, err = run(["analyze", str(mp), "--manifest", str(mf)])
            self.assertEqual(rc, 0, err)
            self.assertIn("Play: tuned seat minus released seat", out)
            self.assertIn("seeker_charges: treated minus other +1.00 (n 1 pair)", out)
            self.assertIn("largest_hit: treated minus other +3.00 (n 1 pair)", out)
            self.assertIn("seeker_skill:Smite: treated minus other +1.00 (n 1 pair)", out)


# --------------------------------------------------------------------------------------------- 5. mine_games


def R(kind, **kw):
    return {"kind": kind, **kw}


ROWS = [
    R("decision", menu_seq=1, unit="u_s", seat="player1", engaged=0, seekers={"player1": "Sigrith Andravos"}),
    R("deploy", card="Knight", owner="player1", round=1, source="deploy_phase", unit="u_k"),
    R("deploy", card="Imp", owner="player2", round=1, source="deploy_phase", unit="e_1"),
    R("deploy", card="Imp", owner="player2", round=1, source="deploy_phase", unit="e_2"),
    R("claim", owner="player1", unit="u_k", card="Knight", relic="R1", round=1),
    R("round_end", round=1, units=["u_k", "e_1", "e_2"]),
    # round 2: Sigrith arrives through a spell; a sacrifice; a banish of the carrier
    R("spell", seat="player1", card="Answer the Call", round=2, targets=["u_k"]),
    R("deploy", card="Sigrith Andravos", owner="player1", round=2, source="spell_deploy", unit="u_s"),
    R("deploy", card="Spirit", owner="player1", round=2, source="deploy_phase", unit="u_sp"),
    R("spell", seat="player1", card="Pact", round=2, targets=["u_sp", "e_2"]),
    R("defeat", owner="player1", unit="u_sp", card="Spirit", round=2),
    R("defeat", owner="player2", unit="e_2", card="Imp", round=2),
    R("spell", seat="player1", card="Bargain", round=2, targets=["u_k"]),
    R("answer", seat="player1", unit="u_s", a_kind="charge", menu=1, round=2, type="action_choose_action"),
    R("skill", seat="player1", unit="u_s", skill="Smite", round=2),
    R("dmg", amount=10, owner="player2", target="e_1", round=2),
    R("attack", seat="player1", attacker="u_s", damage=7, target="e_1", round=2, act=5),
    R("attack", seat="player1", attacker="u_s", damage=4, target="e_1", round=2, act=5),
    R("attack", seat="player1", attacker="u_s", damage=2, target="e_1", round=2, act=5),
    R("attack", seat="player1", attacker="u_k", damage=9, target="e_1", round=2, act=6),
    R("dmg", amount=7, by="u_s", owner="player2", target="e_1", round=2),
    R("answer", seat="player1", unit="u_s", a_kind="charge", menu=2, round=2, type="action_choose_action"),
    R("decision", menu_seq=2, unit="u_s", seat="player1", engaged=1),
    R("attack", seat="player2", attacker="e_1", damage=12, target="u_s", round=2, act=7),
    R("dmg", amount=12, by="e_1", owner="player1", target="u_s", round=2),
    R("round_end", round=2, units=["u_s", "e_1"]),
]


class TestMechanism(unittest.TestCase):
    def test_counts(self):
        m = MG.mechanism(ROWS, "player1", "sigrith")
        self.assertEqual(m["seeker_first_deploy_round"], 2)
        self.assertEqual(m["seeker_deployed_by_spell"], 1)
        self.assertEqual(m["sacrifice_defeats"], 1)
        self.assertEqual(m["carrier_banish_casts"], 1)
        self.assertEqual(m["seeker_charges"], 2)
        self.assertEqual(m["seeker_chained_charges"], 1)
        self.assertEqual(m["largest_hit"], 10)
        self.assertEqual(m["seeker_skill:Smite"], 1)
        # one unit in one activation: u_s made 7 + 4 + 2 in activation 5 (three attacks); u_k 9 in activation 6
        self.assertEqual(m["best_activation_damage"], 13)
        self.assertEqual(m["activations_3plus_attacks"], 1)
        o = MG.mechanism(ROWS, "player2", "jonru")
        self.assertEqual(o["largest_hit"], 12)
        self.assertIsNone(o["seeker_first_deploy_round"])
        self.assertEqual(o["sacrifice_defeats"], 0)
        self.assertEqual(o["best_activation_damage"], 12)
        self.assertEqual(o["activations_3plus_attacks"], 0)

    def test_seeker_by_key_without_a_decision_row(self):
        rows = [r for r in ROWS if r["kind"] != "decision"]
        m = MG.mechanism(rows, "player1", "sigrith")
        self.assertEqual(m["seeker_first_deploy_round"], 2)
        self.assertEqual(m["seeker_chained_charges"], 0, "no decision row: the engagement is not known")

    def test_reader_keeps_what_the_counts_need(self):
        lines = [
            {"kind": "game", "seed": 1},
            {"kind": "decision", "menu_seq": 5, "unit": "u", "seat": "player1", "dfeat": {"engaged_now": 1},
             "candidates": [{"x": 1}], "position": {"players": {"player1": {"seeker": "S"}, "player2": {}}}},
            {"kind": "answer", "a_kind": "charge", "menu": 5, "unit": "u", "seat": "player1", "type": "t"},
            {"kind": "answer", "type": "die_roll"},
            {"kind": "spell", "seat": "player1", "card": "X", "round": 1, "targets": {"units": ["a"], "points": {}}},
            {"kind": "round_end", "round": 1, "units": [{"id": "a", "card": "c"}]},
            {"kind": "attack", "seat": "player1", "attacker": "a", "damage": 3, "act": 4, "die": 9},
        ]  # fmt: skip
        with tempfile.TemporaryDirectory() as d:
            f = Path(d) / "game_0.jsonl"
            f.write_text("\n".join(json.dumps(r, separators=(",", ":")) for r in lines) + "\n", encoding="utf-8")
            got = MG._mech_rows(f)
        self.assertEqual([r["kind"] for r in got], ["decision", "answer", "spell", "round_end", "attack"])
        self.assertEqual(got[4], {"kind": "attack", "seat": "player1", "attacker": "a", "damage": 3, "act": 4})
        self.assertEqual(got[0]["engaged"], 1)
        self.assertEqual(got[0]["seekers"], {"player1": "S"})
        self.assertNotIn("candidates", got[0])
        self.assertEqual(got[2]["targets"], ["a"])
        self.assertEqual(got[3]["units"], ["a"])

    def test_mine_carries_the_block(self):
        u = _unit("M3", "Duskwood Prowler", 2, True, "defeat: enemy +7")
        entries = [_view(2, 10, 10, [u], "Sigrith Andravos"), _view(2, 10, 10, [u], "Sigrith Andravos")]
        rec = _rec(entries, "sigrith", "jonru", seat="player1")
        self.assertIsNone(MG.mine(rec)["mechanism"], "an older record without the rows")
        rec["mech_rows"] = ROWS
        self.assertEqual(MG.mine(rec)["mechanism"]["seeker_charges"], 2)


if __name__ == "__main__":
    unittest.main()
