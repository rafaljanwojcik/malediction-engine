"""Step 12: the third community mode, `plan` (scratchpad design "Community content inside the plan, lookups and
notes"): the handbook (the swaps and the setup block only, the tuned deck guide), the seeded plan and its round line,
the community plays and matchup notes in the lookups, the community notes merged into the notes pick, the trail rows
(the ids shown, the trail-only cond_log row on both seats), the eval arm community_plan (label cpr) against released,
and the analysis' community characters. The off / general / seeker modes and every seat without the mode are what
they were (test_community_mode keeps passing; the untreated seat's replies are compared here byte for byte).

The views, decisions and `deck enemy` answers are the recorded ones the plan and threats tests use (strategy_real,
standard_answer); the community content is the real files.

    python -m unittest tests.test_community_plan   (from scripts/agent_bridge)
"""

from __future__ import annotations

import contextlib
import copy
import hashlib
import io
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import cli  # noqa: E402
import combos as CB  # noqa: E402
import community_content as CC  # noqa: E402
import core as C  # noqa: E402
import eval_pairs as E  # noqa: E402
import game_plan as G  # noqa: E402
import mine_games as MG  # noqa: E402
import notes_view as NV  # noqa: E402
import threats as TH  # noqa: E402
import two_seats as T  # noqa: E402
from test_game_plan import REAL, clean_env, own_deck_answer, plan_core, setup_case  # noqa: E402
from test_s298_notes_wiring import note, store  # noqa: E402
from test_threats import standard_answer  # noqa: E402

KW = {"token_dir": "T", "workdir_base": "W"}
ROW = {"index": 0, "p1": "sigrith", "p2": "griza", "seed": 9501, "plan_seat": "p2"}
NOTES_ENV = "AGENT_BRIDGE_NOTES_FILE"
GRIZA_NOTE = note("griza_fact", "Griza seats won {wr_with} with it vs {wr_without} ({n} seat-games).", own="griza")
SETUP_LINE = "Terrain helps whoever stands on it"  # S1, in the setup block
LATER_LINE = "Round 2's deployment matters most"  # a general-block line the plan mode leaves out
STD_LIST = REAL["setup_plain"]["view"]["opp"]["standard_list"]  # a recorded view's standard-list fact (a real one)
WIN = "take husk_2 and husk_3 for the mastery lead"  # a win the plan's checks store (it names this game's husks)
POWER = "Signature combos ("  # the tuned block's heading (test_s323_tuned_guide)
REAL_NOTES = json.loads((HERE / "notes_community.json").read_text(encoding="utf-8"))
S14 = next(n for n in REAL_NOTES["notes"] if n["id"] == "S14-exposed")
JONRU_LEGACY = "Malwat Cauldron"
HAND_DISCARD = next(n for n in REAL_NOTES["notes"] if n["id"] == "S-hand-discard")
CARDS = {
    c["name"]: c for c in json.loads((HERE.parents[1] / "data" / "card_database.json").read_text("utf-8"))["cards"]
}


def hand_row(name: str) -> dict:
    """A view's me.hand row (lua/agent_view.lua: card, cost, text cut to 100 characters, type) for a real card."""
    c = CARDS[name]
    t = str(c.get("ability_text") or "")
    return {"card": name, "cost": c.get("echo_cost"), "text": t if len(t) <= 100 else t[:97] + "...", "type":
            c.get("card_type")}  # fmt: skip


def jonru_swift_case(dec_id: int = 8) -> tuple[dict, dict, dict]:
    """The recorded Griza view against Mad Jonru (its Legacy on the view; the `deck enemy` answer of his printed list,
    whose Whispers from the Epitaph make an opponent discard) at a swift reaction, Griza holding one payable Ward of
    Valcaris (it prevents damage)."""
    d, v = reaction_case(2, dec_id)
    v["opp"]["legacy"] = dict(v["opp"]["legacy"], card=JONRU_LEGACY)
    v["me"]["hand"] = [hand_row("Ward of Valcaris")]
    return d, v, standard_answer("jonru", v)


def file_block() -> str:
    text = (HERE / "HANDBOOK_COMMUNITY.md").read_text(encoding="utf-8")
    return C._BLOCK_RX.search(text).group(1)


def plan_swaps() -> list:
    new_of = dict(CC.plan_swaps())
    return [(o, new_of.get(o, n)) for o, n in C.community_parts()[1]]


def deploy_case(dec_id: int = 2) -> tuple[dict, dict]:
    """The recorded Griza view at round 1's deploy (setup_case's, phase deploy) and a deploy_select decision."""
    d, v, _de = setup_case()
    v = copy.deepcopy(v)
    v["phase"] = "deploy"
    d = dict(
        d, id=dec_id, type="deploy_select", options=[{"code": "1", "label": "deploy"}, {"code": "2", "label": "x"}]
    )
    return d, v


def action_case(rnd: int = 2, dec_id: int = 3, **extra) -> tuple[dict, dict]:
    """REAL['low'] (Griza against Polinore, a recorded view) at round `rnd`'s activation: Griza's (M2) action menu
    (action_choose_action, activation kind; the options in the shape lua/agent_view.lua sends: kind, target) with an
    attack on E3 (Akhenzan Shieldmage, cost 7, not a Seeker). Fix round 3 (decisions 4 and 5): E5 is moved to z 14
    (it stood 5.3 in rim to rim from E3), so E3 has no other enemy within 6 in and is a target of the acting unit:
    `enemy_key_unsupported:6` holds."""
    v = copy.deepcopy(REAL["low"]["view"])
    v["round"], v["phase"] = rnd, "action"
    next(u for u in v["units"] if u["id"] == "E5")["z"] = 14.0
    d = {
        "status": "decision",
        "id": dec_id,
        "seat": v["me"]["seat"],
        "type": "action_choose_action",
        "unit": "M2",
        "unit_mine": True,
        "round": rnd,
        "options": [
            {"ap": 1, "code": "1", "kind": "attack", "label": "attack E3 (Akhenzan Shieldmage) ranged", "target": "E3"},
            {"ap": 0, "code": "2", "kind": "end", "label": "end activation"},
        ],
        **extra,
    }
    return d, v


def reaction_case(rnd: int = 2, dec_id: int = 4) -> tuple[dict, dict]:
    """A swift reaction inside the enemy's activation (DEFER_AT, own_activation false) on the same view."""
    d, v = action_case(rnd, dec_id)
    d = dict(d, type="swift_reaction", own_activation=False, options=[{"code": "1", "label": "pass"}])
    return d, v


class Base(unittest.TestCase):
    def setUp(self):
        self._env = mock.patch.dict(os.environ, {})
        self._env.start()
        clean_env()
        os.environ.pop(NOTES_ENV, None)
        os.environ.pop(NV.COMMUNITY_ENV, None)
        NV.reset()
        self.tmp = Path(tempfile.mkdtemp())
        p = self.tmp / "notes.json"
        p.write_text(json.dumps(store(GRIZA_NOTE)), encoding="utf-8")
        os.environ[NOTES_ENV] = str(p)

    def tearDown(self):
        NV.reset()
        self._env.stop()

    def core(self, mode="plan", plan=True, lessons=True, lookups=True, guide=True, cond_log=False, **kw):
        c = plan_core(**kw)
        c.set_seat_switches(plan, lessons, lookups=lookups, guide=guide, community=mode)
        c.community_cond_log = cond_log
        c.game_dir = self.tmp / "game"
        c.game_dir.mkdir(exist_ok=True)
        rows: list = []
        c.trail = lambda kind, a, reply: rows.append((kind, copy.deepcopy(a)))
        c.rows = rows
        return c

    @staticmethod
    def show(c, d, v) -> str:
        c.adapter.view_data = v
        c.adapter.queue = [d]
        return c.wait_for_turn(1.0)

    @staticmethod
    def community(c, event=None) -> list:
        return [a for k, a in c.rows if k == "community" and (event is None or a.get("event") == event)]


# ------------------------------------------------------------------------------------------------ 1. the handbook


class TestHandbook(Base):
    def test_plan_mode_is_the_swaps_and_the_setup_block(self):
        raw = (HERE / "HANDBOOK.md").read_text(encoding="utf-8")
        block = CC.setup_block()
        self.assertTrue(block.startswith("## Community advice"))
        for k in ("griza", "nartak", "sigrith"):
            hb = C.handbook_text(k, strategy=False, live=False, tuned=True, community="plan")
            want = (
                C._drop_live_only(C._apply_swaps(raw, plan_swaps()), False).rstrip("\n")
                + "\n\n"
                + block
                + "\n\n"
                + C._deck_section(k, True, "off")
            )
            self.assertEqual(hb, want, k)
            self.assertIn(SETUP_LINE, hb)
            self.assertNotIn(LATER_LINE, hb)
            self.assertNotIn("<!--", hb)

    def test_decision_6_the_plans_own_swap_text(self):
        (old, new), *_ = CC.plan_swaps()
        general = dict(C.community_parts()[1])[old]
        self.assertNotEqual(new, general)
        plan = C.handbook_text("griza", strategy=False, live=False, community="plan")
        gen = C.handbook_text("griza", strategy=False, live=False, community="general")
        self.assertIn(new, plan)
        self.assertNotIn(general, plan)
        self.assertNotIn(old, plan)
        self.assertIn(general, gen, "the general mode keeps the file's swap")
        self.assertNotIn(new, gen)

    def test_the_guide_is_the_tuned_section_never_the_community_copy(self):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / "DECKS_COMMUNITY.md"
            p.write_text("## griza\nGRIZA COMMUNITY GUIDE.\n", encoding="utf-8")
            with mock.patch.object(C, "DECKS_COMMUNITY_PATH", p):
                hb = C.handbook_text("griza", strategy=False, live=False, community="plan", lookups=True, tuned=True)
                self.assertNotIn("GRIZA COMMUNITY GUIDE", hb)
                self.assertIn(POWER, hb)
                self.assertTrue(hb.split(C.LOOKUPS_HELP_HEAD)[0].rstrip("\n").endswith(
                    C._deck_section("griza", True, "off").rstrip("\n")))  # fmt: skip
                self.assertEqual(C._deck_guide("griza", True, "plan"), C._deck_section("griza", True, "off"))
                self.assertIn("GRIZA COMMUNITY GUIDE", C._deck_guide("griza", True, "seeker"))

    def test_the_general_and_seeker_block_shows_no_setup_marker(self):
        block, _swaps = C.community_parts()
        self.assertNotIn("<!--", block)
        self.assertEqual(block, CC.strip_setup_markers(file_block()))
        self.assertIn(CC.SETUP_OPEN, file_block(), "the file holds the markers; the modes never show them")
        self.assertIn(SETUP_LINE, block)
        self.assertIn(LATER_LINE, block)

    def test_the_plan_copy_check_reads_the_plan_handbook(self):
        raw = (HERE / "HANDBOOK.md").read_text(encoding="utf-8")
        got = C._handbook_raw("plan")
        self.assertEqual(got, C._apply_swaps(raw, plan_swaps()).rstrip("\n") + "\n\n" + CC.setup_block())
        self.assertNotEqual(got, C._handbook_raw("general"))
        c = Core_with(mode="plan")
        c.my_seeker = "griza"
        ctx = c._plan_ctx()
        self.assertEqual(ctx["handbook_text"], got)
        self.assertEqual(ctx["guide_text"], C._deck_section("griza", True, "off"))

    def test_the_host_mode_is_never_plan(self):
        os.environ["AGENT_BRIDGE_COMMUNITY"] = "plan"
        self.assertIsNone(C.community_mode())
        self.assertNotIn(SETUP_LINE, C.handbook_text("griza", strategy=False, live=False))
        self.assertEqual(C._community_of("plan"), "plan")
        self.assertEqual(C._community_of("PLAN"), "plan")
        self.assertIsNone(C._community_of("plans"))

    def test_the_seat_keyword(self):
        c = Core_with(mode="plan")
        self.assertEqual(C.seat_handbook_kw(c)["community"], "plan")
        self.assertEqual(c.handbook("griza"), C.handbook_text("griza", **C.seat_handbook_kw(c)))


def Core_with(mode="plan", plan=True, lessons=True, lookups=True, guide=True):
    c = plan_core()
    c.set_seat_switches(plan, lessons, lookups=lookups, guide=guide, community=mode)
    return c


# ------------------------------------------------------------------------------------------- 2. the seat switches


class Sess:
    def __init__(self):
        self.core = C.Core(T_Fake())

    def _trail(self, *_a):
        pass


def T_Fake():
    from test_core import Fake

    return Fake([])


class Game:
    seat_switches = None

    @staticmethod
    def seekers():
        return {"player1": "sigrith", "player2": "griza"}


class TestSeatSwitches(Base):
    def test_the_plan_mode_on_one_seat(self):
        sw = T.seat_switches(True, False, False, "p2", "p2", "p2", guide_seat="both", community_seat="p2",
                             community_mode="plan")  # fmt: skip
        self.assertEqual((sw["player1"]["community"], sw["player2"]["community"]), ("off", "plan"))
        self.assertEqual(T.arm_of(sw["player2"]), "community_plan")
        self.assertEqual(T.arm_of(sw["player1"]), "released")
        self.assertEqual(
            T.switches_line(sw),
            "seat switches: player1 tuned guide, player2 game plan + lessons + lookups + tuned guide + community plan",
        )
        with self.assertRaisesRegex(ValueError, "--community-mode takes one of general, seeker, plan"):
            T.seat_switches(True, False, False, community_seat="p1", community_mode="plans")

    def test_cond_log_on_both_seats_of_a_plan_game_only(self):
        for seat, mode, want in (("p2", "plan", True), ("p1", "plan", True), ("both", "plan", True),
                                 ("p2", "general", False), ("p1", "seeker", False)):  # fmt: skip
            sessions = {s: Sess() for s in T.SEATS}
            sw = T.seat_switches(True, False, False, guide_seat="both", community_seat=seat, community_mode=mode)
            T.apply_seat_switches(Game(), sessions, sw)
            self.assertEqual([sessions[s].core.community_cond_log for s in T.SEATS], [want, want], mode)
        self.assertIn("community_cond_log", C.Core.KEEP_ACROSS_GAMES)
        self.assertFalse(C.Core(T_Fake()).community_cond_log)

    def test_the_cli_takes_plan_per_seat_only(self):
        with tempfile.TemporaryDirectory() as tmp:
            argv = ["--token-file", str(Path(tmp) / "tok"), "serve", "--two-seats", "--community-seat", "p1",
                    "--community-mode", "plan"]  # fmt: skip
            with (
                mock.patch.object(cli, "seat_switches", wraps=T.seat_switches) as sw,
                mock.patch.object(cli, "two_seat_sessions", side_effect=RuntimeError("no game")),
                mock.patch.object(cli, "make_httpd", side_effect=RuntimeError("no listener")),
                contextlib.redirect_stdout(io.TextIOWrapper(io.BytesIO(), encoding="utf-8")),
                self.assertRaises(RuntimeError),
            ):
                cli.main(argv)
            self.assertEqual(sw.call_args.kwargs.get("community_mode"), "plan")
            with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit) as e:
                cli.main(["--token-file", str(Path(tmp) / "tok"), "serve", "--community", "plan"])
            self.assertEqual(e.exception.code, 2, "the host-wide --community has no plan mode")


# ----------------------------------------------------------------------------------- 3. the plan in the core


class TestPlan(Base):
    def run_to_deploy(self, c):
        c.wait_for_turn(1.0)  # the setup decision
        c.act(["1"])
        d, v = deploy_case()
        return self.show(c, d, v)

    def test_the_seed_replaces_the_start_line_at_the_first_deploy_decision(self):
        c = self.core()
        text = self.run_to_deploy(c)
        seed = G.make_seed(CC.load_plan(), "griza")
        self.assertEqual(c.plan.seed, seed)
        lines = G.game_start_lines(seed)
        self.assertNotIn(G.GAME_START_LINE, text)
        self.assertIn("\n".join(lines), text)
        self.assertIn(G.SEED_HEAD, lines[0])
        rows = self.community(c, "start")
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0]["ids"], G.seed_ids(seed))
        # fix round 3 (R29): pinned, not read back from seed_ids: the Seeker's role and rounds, then the general items
        # (decision 2: S11 is one of them now)
        self.assertEqual(
            rows[0]["ids"],
            ["P-griza-1", "P-griza-2", "P-griza-9", "P-griza-3", "P-griza-5", "P-griza-7", "S8", "S7-beacons", "S16",
             "S11", "S10"],
        )  # fmt: skip
        # fix round 3 (R28): the community text's characters without the head (the head's apart)
        self.assertEqual(rows[0]["chars"], len("\n".join(lines[1:])))
        self.assertEqual(rows[0]["head_chars"], len(lines[0]))
        self.assertIs(rows[0]["plan_written"], False)
        self.assertEqual((rows[0]["round"], rows[0]["decision"]), (1, 2))

    def test_outside_the_plan_mode_no_seed(self):
        for mode in ("general", "seeker", "off"):
            c = self.core(mode=mode)
            text = self.run_to_deploy(c)
            self.assertIsNone(c.plan.seed, mode)
            self.assertIn(G.GAME_START_LINE, text)
            self.assertNotIn(G.SEED_HEAD, text)
            self.assertEqual(self.community(c), [])

    def test_the_round_line_once_a_round_from_round_2(self):
        c = self.core()
        self.run_to_deploy(c)
        c.act(["1"])
        line2 = c.plan.round_text(2)[0]
        self.assertTrue(line2.startswith("PLAN R2: "))
        d, v = reaction_case(2, 4)
        self.assertNotIn("PLAN R2: ", self.show(c, d, v), "never at a reaction inside the enemy's activation")
        c.act(["1"])
        d, v = action_case(2, 5)
        text = self.show(c, d, v)
        self.assertEqual(text.count(line2), 1)
        c.act(["1"])
        d, v = action_case(2, 6)
        self.assertNotIn("PLAN R2: ", self.show(c, d, v), "once a round")
        c.act(["1"])
        # fix round 3 (decision 1): Griza has no r3 and no general item starts in R3: R3 gets no line
        self.assertEqual(c.plan.round_text(3), (None, [], False))
        d, v = action_case(3, 7)
        self.assertNotIn("PLAN R3", self.show(c, d, v))
        rl = [a for k, a in c.rows if k == "plan" and a.get("event") == "round_line"]
        self.assertEqual([a["round"] for a in rl], [2])
        self.assertIsInstance(rl[0]["decision"], int)
        self.assertEqual(rl[0]["chars"], len(line2))
        self.assertEqual(rl[0]["ids"], ["P-griza-1", "S11", "S10"])  # pinned (R29): r2's id, then S11 and S10

    def test_a_reshow_at_the_same_decision_holds_the_line_once(self):
        """Fix round 3 (R7): a re-show says the round line through round_line (its trail row, once a round)."""
        c = self.core()
        self.run_to_deploy(c)
        c.act(["1"])

        said_at = []

        def reshow(book, now, rnd, dno):
            said_at.append(dno)
            return G.reshow_block(book, now, [("lead", "the lead fell")], dno)

        d, v = action_case(2, 5)
        with mock.patch.object(G.PlanBook, "reshow", reshow):
            text = self.show(c, d, v)
            c.act(["1"])
            again = self.show(c, *action_case(2, 6))
        self.assertEqual(text.count("PLAN R2: "), 1)
        self.assertNotIn("PLAN R2: ", again, "a later re-show in the round does not say it again")
        self.assertEqual(c.plan.round_said, 2, "said: no second line later this round")
        rl = [a for k, a in c.rows if k == "plan" and a.get("event") == "round_line"]
        self.assertEqual([a["round"] for a in rl], [2], "one row, for the showing")
        self.assertEqual(rl[0]["decision"], said_at[0], "the row is the first re-show's decision")

    def test_no_round_line_at_any_prompt_inside_the_enemys_activation(self):
        """Fix round 3 (R23): a Jinx discard (not a DEFER_AT reaction) inside the enemy's activation gets no line; the
        seat's next own decision of the round does."""
        c = self.core()
        self.run_to_deploy(c)
        c.act(["1"])
        d, v = action_case(2, 4)
        d = dict(d, type="jinx_discard", own_activation=False, options=[{"code": "1", "label": "discard Ward"}])
        d.pop("unit")
        self.assertNotIn("PLAN R2: ", self.show(c, d, v))
        c.act(["1"])
        self.assertIn("PLAN R2: ", self.show(c, *action_case(2, 5)))

    def test_an_act_with_round_fields_then_an_answer(self):
        """Fix round 3 (R1): `plan game` with r2: (the start block invites it) and then a game answer: the answer goes
        to the game, r2 is stored, nothing else is sent as a step."""
        c = self.core()
        text = self.run_to_deploy(c)
        self.assertIn(G.SEED_HEAD, text)
        n = len(c.adapter.answers)
        reply = c.act(["plan game", "win: " + WIN, "r2: hold the line near husk_2 and trade only up", "1"])
        self.assertEqual(c.adapter.answers[n:], [(2, "1", None)], reply)
        self.assertNotIn("NOT CARRIED OUT", reply)
        self.assertEqual(c.plan.game.fields.get("r2"), "hold the line near husk_2 and trade only up")
        self.assertEqual(c.plan.game.fields.get("win"), WIN)

    def test_outside_the_plan_mode_the_split_is_what_it_was(self):
        for mode in ("general", "off"):
            c = self.core(mode=mode)
            self.run_to_deploy(c)
            with mock.patch.object(G, "split_plan_steps", wraps=G.split_plan_steps) as spy:
                c.act(["plan game", "win: mastery lead", "1"])
            self.assertEqual(spy.call_args.kwargs, {}, mode)

    def test_the_start_block_with_a_game_plan_written_at_the_planning_step(self):
        """Fix round 3 (R3, decision 9): the book is seeded at the table's planning step (a `plan game` there keeps its
        role: and r2:), and the start block shows at the first R1 deploy decision beside the written plan."""
        d0, v0, de = setup_case()
        step = {"status": "decision", "id": 1, "seat": v0["me"]["seat"], "type": G.STEP_TYPE, "round": 1,
                "options": [{"code": "1", "label": "start"}], "own_activation": False}  # fmt: skip
        c = self.core(queue=[step])
        c.wait_for_turn(1.0)
        self.assertIsNotNone(c.plan.seed, "seeded at the step")
        # `plan game` waits for the deploy decision; `plan amend r2:` at the step makes the game plan (R26's path)
        c.plan_cmd("amend r2: trade up only near husk_2")
        self.assertTrue(c.plan.written("game"))
        self.assertEqual(c.plan.game.fields.get("r2"), "trade up only near husk_2")
        c.plan_cmd("setup\ncorner: either\nr1: two cheap units to husk_1")
        d, v = deploy_case(3)
        text = self.show(c, d, v)
        lines = G.game_start_lines(c.plan.seed)
        head = c._seed_beside_head(G, c.plan)
        self.assertIn("\n".join([head, *lines[1:]]), text)
        self.assertIn(f"your game plan v{c.plan.v} is stored", head)
        self.assertNotIn(lines[0], text, "not the head that invites a plan")
        (row,) = self.community(c, "start")
        self.assertIs(row["plan_written"], True)
        self.assertEqual(row["ids"], G.seed_ids(c.plan.seed))
        self.assertEqual(row["chars"], len("\n".join(lines[1:])))

    def test_the_start_block_after_an_early_amend(self):
        """Fix round 3 (R3): a game plan made by `plan amend r2:` at a setup decision: the block still shows."""
        c = self.core()
        c.wait_for_turn(1.0)
        c.plan_cmd("amend r2: trade up only near husk_2")
        self.assertTrue(c.plan.written("game"))
        c.act(["1"])
        text = self.show(c, *deploy_case())
        self.assertIn(G.SEED_HEAD + " beside it", text)
        self.assertEqual(len(self.community(c, "start")), 1)

    def test_outside_the_mode_a_written_plan_gets_no_start_line(self):
        c = self.core(mode="general")
        c.wait_for_turn(1.0)
        c.plan_cmd("game\nwin: " + WIN)
        self.assertTrue(c.plan.written("game"))
        c.act(["1"])
        text = self.show(c, *deploy_case())
        self.assertNotIn(G.GAME_START_LINE, text)
        self.assertNotIn(G.SEED_HEAD, text)

    def test_the_book_round_trip_keeps_the_seed_record(self):
        """R29: to_dict / from_dict keep `seeded` and the round-line count (the plan mode's book)."""
        c = self.core()
        self.run_to_deploy(c)
        self.assertIn("stored", c.plan_cmd("game\nwin: " + WIN))
        c.act(["1"])
        self.show(c, *action_case(2, 5))
        b = G.PlanBook.from_dict(json.loads(json.dumps(c.plan.to_dict())))
        self.assertEqual((b.seeded, b.round_lines), (["role", "r1", "r2"], 1))
        self.assertEqual(b.summary()["community"], c.plan.summary()["community"])

    def test_no_round_line_with_the_plan_off_or_outside_the_mode(self):
        for kw in ({"plan": False}, {"mode": "general"}):
            c = self.core(**kw)
            self.run_to_deploy(c)
            c.act(["1"])
            d, v = action_case(2, 5)
            self.assertNotIn("PLAN R2: ", self.show(c, d, v), kw)

    def test_nothing_in_the_plan_mode_stops_an_action(self):
        c = self.core()
        self.run_to_deploy(c)
        n = len(c.adapter.answers)
        c.act(["1"])
        self.assertEqual(len(c.adapter.answers), n + 1, "the first deploy act with no plan written goes at once")
        d, v = action_case(2, 5)
        self.show(c, d, v)
        c.act(["plan amend r2: hold the line near the husks and trade only up", "1"])
        self.assertEqual(len(c.adapter.answers), n + 2, "an act with a round amend goes at once")
        self.assertEqual(c.plan.game.fields.get("r2"), "hold the line near the husks and trade only up")
        self.assertFalse(c.summary()["game_plan"]["first_act_stopped"])
        stops = [a for k, a in c.rows if k == "plan" and a.get("event") in ("stop", "first_stop", "rule_stop")]
        self.assertEqual(stops, [])

    def test_an_adopted_seed_text_is_never_refused(self):
        c = self.core()
        self.run_to_deploy(c)
        seed = c.plan.seed["fields"]
        reply = c.plan_cmd(
            "game\nwin: mastery lead through claims and kills\ntargets: E2 Polinore\nr1: " + seed["r1"]
            + "\nr2: " + seed["r2"]
        )  # fmt: skip
        self.assertNotIn("REFUSED", reply)
        self.assertEqual(c.plan.game.fields.get("r2"), seed["r2"])

    def test_the_seed_holds_with_no_plan_written(self):
        c = self.core()
        self.run_to_deploy(c)
        self.assertFalse(c.plan.written("game"))
        self.assertIn(G.SEED_HEAD, c.plan_cmd(""))


# ---------------------------------------------------------------------------------------------- 4. the lookups


class TestLookups(Base):
    def test_the_first_sheet_holds_the_community_plays_after_the_base_sheet(self):
        c = self.core()
        text = c.wait_for_turn(1.0)
        base = CB.sheet("griza")
        block, ids = CB.community_block("griza", C.standard_deck("griza"), CC.load_combos())
        self.assertTrue(block and ids)
        self.assertIn(C.SHEET_HEAD + "\n" + base + "\n" + block, text)
        rows = self.community(c, "combos")
        self.assertEqual([(r["ids"], r["at"], r["chars"]) for r in rows], [(ids, "first", len(block) + 1)])
        again = c.helper("combos", "sheet")
        self.assertEqual(again, base + "\n" + block)
        self.assertEqual(self.community(c, "combos")[-1]["at"], "combos sheet")

    def test_outside_the_mode_the_sheet_as_it_was(self):
        for mode in ("general", "seeker", "off"):
            c = self.core(mode=mode)
            text = c.wait_for_turn(1.0)
            self.assertIn(C.SHEET_HEAD + "\n" + CB.sheet("griza"), text)
            self.assertNotIn(CB.COMMUNITY_HEAD, text, mode)
            self.assertEqual(c.helper("combos", "sheet"), CB.sheet("griza"))
            self.assertEqual(self.community(c), [])

    def jonru_case(self):
        d, v = action_case(2, 5)
        v["opp"]["legacy"] = dict(v["opp"]["legacy"], card=JONRU_LEGACY)
        return d, v, standard_answer("jonru", v)

    def test_threats_deck_ends_with_the_matchup_notes(self):
        d, v, de = self.jonru_case()
        c = self.core(deck_enemy=de)
        self.show(c, d, v)
        got = c.helper("threats", "deck")
        base = TH.profile_text(c._lookup_deck(v, c.cur), v)
        self.assertTrue(got.startswith(base + "\n" + TH.MATCHUP_HEAD), got[-400:])
        m14 = next(m for m in CC.load_matchups() if m["id"] == "M14")
        self.assertIn("- " + m14["text"], got)
        rows = self.community(c, "matchups")
        self.assertEqual([r["ids"] for r in rows], [["M14"]])
        self.assertEqual(rows[0]["chars"], len(got) - len(base))

    def test_the_matchups_read_both_seekers_and_legacies(self):
        d, v, de = self.jonru_case()
        c = self.core(deck_enemy=de)
        self.show(c, d, v)
        with mock.patch.object(TH, "profile_with_matchups", wraps=TH.profile_with_matchups) as spy:
            c.helper("threats", "deck")
        kw = spy.call_args.kwargs
        self.assertEqual(spy.call_args.args[3:5], ("griza", "jonru"))
        self.assertEqual(kw["own_extra"], [v["me"]["seeker"], v["me"]["legacy"]["card"]])
        self.assertEqual(kw["enemy_extra"], [de["seeker"], JONRU_LEGACY])
        self.assertEqual(kw["own_list"], C.standard_deck("griza"))

    def test_outside_the_mode_threats_deck_as_it_was(self):
        d, v, de = self.jonru_case()
        c = self.core(mode="general", deck_enemy=de)
        self.show(c, d, v)
        got = c.helper("threats", "deck")
        self.assertEqual(got, TH.profile_text(c._lookup_deck(v, c.cur), v))
        self.assertNotIn(TH.MATCHUP_HEAD, got)

    def test_a_failing_matchup_part_keeps_the_profile(self):
        """Fix round 3 (R25): the community trailer raising (or not keeping the profile as its prefix) costs nothing of
        the profile: it is shown alone, the failure counted (`community`), no matchups row."""
        d, v, de = self.jonru_case()
        for patch in ({"side_effect": RuntimeError("bad entry")}, {"return_value": ("something else", ["M14"])}):
            c = self.core(deck_enemy=de)
            self.show(c, d, v)
            with mock.patch.object(TH, "profile_with_matchups", **patch):
                got = c.helper("threats", "deck")
            self.assertEqual(got, TH.profile_text(c._lookup_deck(v, c.cur), v), patch)
            self.assertEqual(c.trigger_failures.get("community"), 1, patch)
            self.assertNotIn("threats", c.trigger_failures, patch)
            self.assertEqual(self.community(c, "matchups"), [], patch)

    def test_a_failing_community_play_block_keeps_the_sheet(self):
        """Fix round 3 (R25): the community plays raising: the base sheet alone, at the first decision and on `combos
        sheet`; counted (`community`), no combos row."""
        c = self.core()
        with mock.patch.object(CB, "sheet_with_community", side_effect=RuntimeError("bad play")):
            text = c.wait_for_turn(1.0)
            again = c.helper("combos", "sheet")
        self.assertIn(C.SHEET_HEAD + "\n" + CB.sheet("griza"), text)
        self.assertNotIn(CB.COMMUNITY_HEAD, text)
        self.assertEqual(again, CB.sheet("griza"))
        self.assertEqual(c.trigger_failures.get("community"), 2)
        self.assertNotIn("combos", c.trigger_failures)
        self.assertEqual(self.community(c, "combos"), [])

    def test_the_play_gate_reads_the_list_read_at_the_first_decision(self):
        """R29: the seat's own list read at its first decision (Core.plan_own, its `deck` answer), not the printed box
        list, gates a play: a list without Rush of Salvation shows no Griza play on `combos sheet`."""
        c = self.core()
        hand = [h["card"] for h in c.adapter.view_data["me"].get("hand") or []]
        ans = own_deck_answer(hand=hand)
        ans["cards"] = [x for x in ans["cards"] if x["card"] != "Rush of Salvation"]
        c.adapter.query_reply["deck"] = ans
        c.wait_for_turn(1.0)
        self.assertTrue(c.plan_own and "Rush of Salvation" not in c.plan_own)
        self.assertEqual(c.helper("combos", "sheet"), CB.sheet("griza"))
        c.plan_own = {**c.plan_own, "Rush of Salvation": 1}
        self.assertIn(CB.COMMUNITY_HEAD, c.helper("combos", "sheet"))


# ------------------------------------------------------------------------------------------------ 5. the notes


class TestNotes(Base):
    def test_the_community_note_shows_at_its_decision_in_the_plan_mode(self):
        d, v = action_case(2, 5)
        self.assertIn("enemy_key_unsupported:6", NV.community_tags(v, d))
        c = self.core()
        text = self.show(c, d, v)
        self.assertIn(NV.timed_line(S14, "activation"), text)
        rows = [a for k, a in c.rows if k == "notes" and a.get("event") == "timed" and a.get("id") == "S14-exposed"]
        self.assertEqual(len(rows), 1)
        self.assertIs(rows[0]["community"], True)
        self.assertEqual(rows[0]["chars"], len(NV.timed_line(S14, "activation")))

    def test_never_outside_the_plan_mode(self):
        d, v = action_case(2, 5)
        for mode in ("general", "seeker", "off"):
            c = self.core(mode=mode)
            text = self.show(c, d, v)
            self.assertNotIn(S14["text"][:40], text, mode)
            timed = [a for k, a in c.rows if k == "notes" and a.get("event") == "timed"]
            self.assertTrue(all("community" not in a for a in timed), mode)

    def test_the_discard_note_keys_on_the_enemys_starting_list(self):
        d, v, de = jonru_swift_case()
        c = self.core(deck_enemy=de)
        self.assertIn(NV.timed_line(HAND_DISCARD, "swift"), self.show(c, d, v))
        self.assertIn("enemy:hand_discard", c._community_effects(NV))
        # the same table against Polinore (no hand discard in its list): not shown
        d2, v2 = reaction_case(2, 9)
        v2["me"]["hand"] = [hand_row("Ward of Valcaris")]
        c2 = self.core()
        self.assertNotIn(HAND_DISCARD["text"][:40], self.show(c2, d2, v2))

    def test_a_shown_community_note_is_found_for_the_threat_list(self):
        d, v = action_case(2, 5)
        c = self.core()
        self.show(c, d, v)
        self.assertIn("S14-exposed", [n["id"] for n in c._notes_shown_so_far(NV)])

    def test_an_id_both_stores_hold_is_ours(self):
        """R29: a shown id that both stores hold is looked up in ours (the community store never shadows our note)."""
        ours = note("S14-exposed", "Our own text for this id ({n} seat-games).", own="griza")
        (self.tmp / "notes.json").write_text(json.dumps(store(GRIZA_NOTE, ours)), encoding="utf-8")
        NV.reset()
        c = self.core()
        c.notes_state.setdefault("timed", {})["S14-exposed"] = [2]
        got = [n for n in c._notes_shown_so_far(NV) if n["id"] == "S14-exposed"]
        self.assertEqual([n["text"] for n in got], [ours["text"]])

    def test_the_shared_limit(self):
        d, v = action_case(2, 5)
        c = self.core()
        with mock.patch.object(NV, "PER_DECISION", 0):
            text = self.show(c, d, v)
        self.assertNotIn(S14["text"][:40], text)


# --------------------------------------------------------------------- 6. cond_log and the untreated seat


def released_core(cond_log: bool, base: Base, **kw):
    """The released seat of the community arms: tuned guide, no plan, no notes, no lookups, the mode off."""
    return base.core(mode="off", plan=False, lessons=False, lookups=False, guide=True, cond_log=cond_log, **kw)


def drive(base: Base, c) -> list:
    out = [c.wait_for_turn(1.0), c.act(["1"])]
    for d, v in (deploy_case(), action_case(2, 5), reaction_case(2, 6), action_case(3, 7)):
        out.append(base.show(c, d, v))
        out.append(c.state("full"))
        out.append(c.act(["1"]))
    out.append(json.dumps(c.summary(), sort_keys=True, default=str))
    return out


class TestCondLog(Base):
    def test_the_untreated_seats_replies_are_the_released_seats(self):
        plain, logged = released_core(False, self), released_core(True, self)
        a, b = drive(self, plain), drive(self, logged)
        self.assertEqual(a, b)
        self.assertEqual(self.community(plain), [])
        rows = self.community(logged, "cond_log")
        self.assertEqual(len(rows), 5, "one row a decision: setup, deploy, R2 x2, R3 (state re-renders log nothing)")
        self.assertEqual([(r["round"], r["id"]) for r in rows], [(1, 1), (1, 2), (2, 5), (2, 6), (3, 7)])
        self.assertEqual(plain.adapter.queries, logged.adapter.queries, "no query of its own")
        self.assertEqual([k for k, _a in plain.rows], [k for k, _a in logged.rows if k != "community"])

    def test_the_row_names_the_tags_and_the_due_notes(self):
        c, plain = released_core(True, self), released_core(False, self)
        d, v = action_case(2, 5)
        self.show(c, d, v)
        self.show(plain, d, v)
        (row,) = self.community(c, "cond_log")
        self.assertEqual((row["round"], row["kind"], row["id"]), (2, "activation", 5))
        self.assertIn("enemy_key_unsupported:6", row["tags"])
        self.assertIn("S14-exposed", row["due"])
        d3, v3, de3 = jonru_swift_case()
        # fix round 3 (R9, decision 3): the enemy's starting list from the view's standard-list fact (a real one)
        v3["opp"]["standard_list"] = STD_LIST
        c3 = released_core(True, self, deck_enemy=de3)
        self.show(c3, d3, v3)
        row3 = self.community(c3, "cond_log")[-1]
        self.assertIn("small_hand_answer_payable", row3["tags"])
        self.assertIn("S-hand-discard", row3["due"])
        self.assertEqual(c.adapter.queries, plain.adapter.queries, "no query of its own")

    def test_what_only_some_seats_hold_changes_nothing_logged(self):
        """Fix round 3 (R9, decision 3): a seat's `deck enemy` answer (filled by its own lookups or hints), the list
        read at its first decision and the enemy's piles never reach the cond_log row. Against Jonru's imported list
        (no standard-list fact: hidden from both seats) S-hand-discard is due on neither seat, whatever one holds."""
        d, v, de = jonru_swift_case()
        bare, holding = released_core(True, self, deck_enemy=de), released_core(True, self, deck_enemy=de)
        holding._low_deck = holding._quiet_deck = (("any",), copy.deepcopy(de))  # the lookups' and hints' caches
        holding.plan_own = {"Whispers from the Epitaph": 2, "Ward of Valcaris": 1}
        piles = {"enemy_left": {"Ward of Valcaris": 1}, "enemy_discard": []}
        with mock.patch.object(C.Core, "_notes_piles", return_value=piles), \
                mock.patch.object(NV, "community_cond_log", wraps=NV.community_cond_log) as spy:  # fmt: skip
            for c in (bare, holding):
                self.show(c, d, v)
        self.assertEqual([call.args[3] for call in spy.call_args_list], [None, None], "never the piles")
        rows = [self.community(c, "cond_log") for c in (bare, holding)]
        self.assertEqual(rows[0], rows[1])
        self.assertNotIn("S-hand-discard", rows[1][0]["due"])
        self.assertEqual(bare._cond_effects(NV, v), holding._cond_effects(NV, v))
        # the view says Jonru plays his box deck: due on both
        for c in (bare, holding):
            c._cond_logged = None
            c.std_list = STD_LIST
            c._community_cond_row(d, v)
        self.assertEqual(
            [self.community(c, "cond_log")[-1]["due"] for c in (bare, holding)].count(["S-hand-discard"]), 2
        )

    def test_the_enemy_key_comes_from_the_view(self):
        """Fix round 3 (R9): the cond_log row's enemy Seeker: the view's Legacy, else its Seeker row, else the host's
        Seeker; never the enemy Seeker of a `deck enemy` answer only this seat read."""
        c = released_core(True, self)
        d, v = action_case(2, 5)
        self.assertEqual(c._cond_enemy_key(v), "polinore")  # its Legacy card
        v["opp"]["legacy"] = None
        self.assertEqual(c._cond_enemy_key(v), "polinore")  # its Seeker's row
        v["units"] = [u for u in v["units"] if not (u.get("seeker") and not u.get("mine"))]
        c._plan_lists_cache = {"enemy_seeker": "Mad Jonru, Starving Maw"}  # only this seat's `deck enemy` read it
        c.host_seekers = ("griza", "nartak")
        self.assertEqual(c._cond_enemy_key(v), "nartak")

    def test_a_note_keyed_on_the_enemy_seeker_reads_the_views_enemy(self):
        """Fix round 3 (R9): the row's enemy Seeker is the view's, not the one a `deck enemy` answer only this seat read
        named. A community note keyed on Jonru (the real S13 note with its enemy key set; no box note is keyed on an
        enemy Seeker today) is not due against Polinore's Seeker row, whatever that cache says."""
        s13 = next(n for n in REAL_NOTES["notes"] if n["id"] == "S13")
        keyed = dict(copy.deepcopy(s13), id="S13-jonru", keys=dict(s13["keys"], enemy="jonru"))
        p = self.tmp / "community_notes.json"
        p.write_text(json.dumps({**REAL_NOTES, "notes": [keyed]}), encoding="utf-8")
        os.environ[NV.COMMUNITY_ENV] = str(p)
        NV.reset()
        d, v = reaction_case(2, 4)
        v["opp"]["legacy"] = None  # the enemy Seeker named by its row only (Polinore)
        v["me"]["hand"] = [hand_row("Ward of Valcaris")]
        d = dict(d, unit="E1", options=[{"code": "1", "kind": "swift", "card": "Ward of Valcaris", "label":
                 "cast Ward of Valcaris (1)"}, {"code": "2", "label": "pass"}])  # fmt: skip
        c = released_core(True, self)
        c._plan_lists_cache = {"enemy_seeker": "Mad Jonru, Starving Maw"}  # only this seat's `deck enemy` read it
        self.show(c, d, v)
        row = self.community(c, "cond_log")[-1]
        self.assertNotIn("S13-jonru", row["due"])
        v2 = copy.deepcopy(v)
        v2["opp"]["legacy"] = {"card": JONRU_LEGACY}
        c2 = released_core(True, self)
        self.show(c2, d, v2)
        self.assertIn("S13-jonru", self.community(c2, "cond_log")[-1]["due"], "the note is due against Jonru")

    def test_the_log_row_leaves_the_replys_hints_to_the_reply_row(self):
        """Fix round 3 (R24): with the session's trail writer, the hints a reply showed go on the reply's row, never
        on the cond_log row written while the reply was made."""
        import session as S

        c = released_core(True, self)
        rows_dir = self.tmp / "trail"
        rows_dir.mkdir()
        sess = type("Sess", (), {"cfg": {"workdir": str(rows_dir)}, "seat": "player1", "core": c})()
        c.trail = lambda kind, a, reply: S.Session._trail(sess, kind, a, reply)

        def hints(d, v):
            c._hint_shown_since = [*(getattr(c, "_hint_shown_since", None) or []), "a_hint"]
            return ["HINT: a hint line"]

        with mock.patch.object(c, "_hint_lines", hints):
            c.adapter.view_data, c.adapter.queue = action_case(2, 5)[1], [action_case(2, 5)[0]]
            reply = c.wait_for_turn(1.0)
        S.Session._trail(sess, "wait", {}, reply)  # the session's own row for the reply
        got = [json.loads(x) for x in (rows_dir / "agent_trail_player1.jsonl").read_text("utf-8").splitlines()]
        self.assertEqual([(r["kind"], r.get("hints")) for r in got], [("community", None), ("wait", ["a_hint"])])

    def test_both_seats_log_alike(self):
        treated, other = self.core(cond_log=True), released_core(True, self)
        d, v = action_case(2, 5)
        for c in (treated, other):
            self.show(c, d, v)
        strip = [{k: x for k, x in r.items() if k != "decision"} for r in self.community(treated, "cond_log")]
        self.assertEqual(strip, [{k: x for k, x in r.items() if k != "decision"}
                                 for r in self.community(other, "cond_log")])  # fmt: skip

    def test_a_failing_log_changes_nothing(self):
        plain = released_core(False, self)
        broken = released_core(True, self)
        with mock.patch.object(NV, "community_cond_log", side_effect=RuntimeError("boom")):
            self.assertEqual(drive(self, plain), drive(self, broken))
        self.assertEqual(broken.trigger_failures, plain.trigger_failures)


# ---------------------------------------------------------------------------------------------- 7. the eval arm


def seat_switches_of(args: list) -> dict:
    return T.seat_switches(True, False, False, E._flag(args, "--game-plan-seat"), E._flag(args, "--lessons-seat"),
                           E._flag(args, "--lookups-seat"), guide_seat=E._flag(args, "--guide-seat"),
                           community_seat=E._flag(args, "--community-seat"),
                           community_mode=E._flag(args, "--community-mode"))  # fmt: skip


class TestArm(Base):
    def test_serve_args(self):
        a = E.serve_args(dict(ROW, arm="community_plan", against="released"), notes_file="N", **KW)
        lab = "000_sigrith_griza_s9501_cprp2"
        self.assertEqual(
            a,
            ["--port", "9900", "--token-file", str(Path("T") / f"token_{lab}"), "serve", "--two-seats",
             "--p1-seeker", "sigrith", "--p2-seeker", "griza", "--seed", "9501", "--game-plan-seat", "p2",
             "--lessons-seat", "p2", "--lookups-seat", "p2", "--guide-seat", "both", "--community-seat", "p2",
             "--community-mode", "plan", "--notes-file", "N", "--workdir", str(Path("W") / lab)],
        )  # fmt: skip
        with self.assertRaisesRegex(ValueError, "--notes-file"):
            E.serve_args(dict(ROW, arm="community_plan", against="released"), **KW)
        self.assertEqual(E.arm_pairing("community_plan", "released"), "community_plan_vs_released")
        self.assertEqual(E.word_of(lab), "cpr")
        self.assertEqual(E.pair_of("sigrith_griza_s9501_cprp2"), "sigrith_griza_s9501")
        with self.assertRaises(ValueError):
            E.arm_pairing("community_plan", "control")

    def test_the_other_seat_is_exactly_the_released_seat_of_the_community_arms(self):
        for row in (ROW, dict(ROW, plan_seat="p1")):
            cp = E.serve_args(dict(row, arm="community_plan", against="released"), notes_file="N", **KW)
            cg = E.serve_args(dict(row, arm="community_general", against="released"), **KW)
            treated = E.SEAT_OF[row["plan_seat"]]
            other = "player1" if treated == "player2" else "player2"
            a, b = seat_switches_of(cp), seat_switches_of(cg)
            self.assertEqual(a[other], b[other])
            self.assertEqual(T.arm_of(a[other]), "released")
            self.assertEqual(T.arm_of(a[treated]), "community_plan")
            seekers = {"player1": row["p1"], "player2": row["p2"]}
            self.assertEqual(
                E.seat_handbook({"args": cp, "seekers": seekers}, other),
                E.seat_handbook({"args": cg, "seekers": seekers}, other),
            )
            hb = E.seat_handbook({"args": cp, "seekers": seekers}, treated)
            self.assertEqual(
                hb,
                C.handbook_text(seekers[treated], plan=True, lessons=True, lookups=True, tuned=True, live=False,
                                community="plan"),
            )  # fmt: skip
            self.assertIn(SETUP_LINE, hb)
            self.assertNotIn(LATER_LINE, hb)

    def test_manifest_and_briefs(self):
        man = E.manifest(E.design([("sigrith", "griza")], 1, seed=9501), None, arm="community_plan",
                         against="released", notes_file="N", notes_info={"sha": "abc"}, **KW)  # fmt: skip
        g = man["games"][0]
        self.assertEqual(g["seat_arms"], {"player1": "community_plan", "player2": "released"})
        self.assertEqual(g["arm_pairing"], "community_plan_vs_released")
        self.assertTrue(g["label"].endswith("_cprp1"))
        self.assertEqual(g["notes_sha"], "abc")
        for s in ("player1", "player2"):
            self.assertEqual(g["handbooks"][s], E.handbook_facts(E.seat_handbook(g, s)))
        self.assertNotEqual(g["handbooks"]["player1"], g["handbooks"]["player2"])
        t, r = E.brief_text(g, "player1"), E.brief_text(g, "player2")
        for cmd in ("`threats`", "`combos`", "`plan`", "`lessons`"):
            self.assertIn(cmd, t, cmd)
            self.assertNotIn(cmd, r, cmd)
        self.assertIn(E.PLAN_LINES[0], t)
        self.assertIn(E.LOOKUP_LINES[0], t)
        self.assertTrue(E._treated({"arm": "community_plan"}))
        self.assertIn("community_plan", man["design"]["arm"])

    def test_design_needs_and_freezes_the_notes(self):
        from test_s323_tuned_guide import run

        with tempfile.TemporaryDirectory() as td:
            argv = ["design", "sigrith:griza", "--seeds", "1", "--seed", "9701", "--arm", "community_plan",
                    "--against", "released", "--token-dir", str(Path(td) / "tokens"),
                    "--workdir-base", str(Path(td) / "games"), "--manifest", str(Path(td) / "m.json")]  # fmt: skip
            rc, _out, err = run(argv)
            self.assertEqual(rc, 2)
            self.assertIn("--notes-file", err)
            nf = Path(td) / "notes.json"
            nf.write_text(json.dumps(store(GRIZA_NOTE)), encoding="utf-8")
            rc, out, err = run([*argv, "--notes-file", str(nf)])
            self.assertEqual(rc, 0, err)
            self.assertIn("community_plan_vs_released", out)
            man = json.loads((Path(td) / "m.json").read_text(encoding="utf-8"))
            for g in man["games"]:
                self.assertIn("--notes-file", g["args"])
                self.assertTrue(g["notes_sha"])
                self.assertEqual(g["args"][g["args"].index("--community-mode") + 1], "plan")

    def test_analyze_reports_the_community_characters(self):
        man = E.manifest(E.design([("sigrith", "griza")], 1, seed=9501), None, arm="community_plan",
                         against="released", notes_file="N", **KW)  # fmt: skip
        g = man["games"][0]
        cc = {"start": 10, "round_lines": 20, "combos": 30, "matchups": 0, "notes": 5, "total": 65, "ids": ["S13"]}
        mined = [
            {"game": f"{g['label']}/player1", "seat": "player1", "connector": {"replies_over_30000": 0,
             "largest_reply": 9, "community_chars": cc}},
            {"game": f"{g['label']}/player2", "seat": "player2", "connector": {"replies_over_30000": 0,
             "largest_reply": 9}},
        ]  # fmt: skip
        rows = {r["seat"]: r for r in E.delivery_check(man, mined) if r["label"] == g["label"]}
        self.assertEqual(rows["player1"]["community_chars"], cc)
        self.assertNotIn("community_chars", rows["player2"])
        text = E.delivery_text(list(rows.values()))
        self.assertIn("community text 65 chars (start 10, round_lines 20, combos 30, matchups 0, notes 5)", text)
        self.assertEqual(text.count("community text"), 1)
        no_man = E.delivery_check(None, mined)
        self.assertEqual([r.get("community_chars") for r in no_man], [cc, None])

    # -- fix round 3 (R2, decision 10): the community content files hashed into the design and checked by analyze
    def cpr_manifest(self, files=None):
        with mock.patch.object(C, "community_files_sha", return_value=files) if files else contextlib.nullcontext():
            return E.manifest(E.design([("sigrith", "griza")], 1, seed=9501), None, arm="community_plan",
                              against="released", notes_file="N", **KW)  # fmt: skip

    @staticmethod
    def mined_of(man, files_of_treated) -> list:
        out = []
        for g in man["games"]:
            for s in ("player1", "player2"):
                con = {"community_files": files_of_treated} if s == g["plan_seat"] and files_of_treated else {}
                out.append({"game": f"{g['label']}/{s}", "seat": s, "scalars": {"mean_lead_r2_on": 1},
                            "through": {"result": "win"}, "arm": g["seat_arms"][s], "connector": con})  # fmt: skip
        return out

    def test_the_manifest_records_the_community_files(self):
        man = self.cpr_manifest()
        want = C.community_files_sha(fresh=True)
        self.assertEqual(sorted(want), sorted(C.COMMUNITY_FILES))
        self.assertTrue(all(len(s) == 64 for s in want.values()))
        for g in man["games"]:
            self.assertEqual(g["community_files"], want)
        self.assertEqual(man["design"]["community_files"], want)
        other = E.manifest(E.design([("sigrith", "griza")], 1, seed=9501), None, arm="community_general",
                           against="released", **KW)  # fmt: skip
        self.assertNotIn("community_files", other["games"][0])
        self.assertNotIn("community_files", other["design"])

    def test_a_missing_content_file_stops_the_design(self):
        files = dict(C.community_files_sha(fresh=True), **{"MATCHUPS_COMMUNITY.json": None})
        with (
            mock.patch.object(C, "community_files_sha", return_value=files),
            self.assertRaisesRegex(ValueError, "MATCHUPS_COMMUNITY.json"),
        ):
            E.manifest(E.design([("sigrith", "griza")], 1, seed=9501), None, arm="community_plan", against="released",
                       notes_file="N", **KW)  # fmt: skip

    def test_analyze_refuses_a_treated_seat_with_other_content(self):
        man = self.cpr_manifest()
        files = man["games"][0]["community_files"]
        rows = E.analysis_rows(self.mined_of(man, files), man)
        self.assertEqual(len([r for r in rows if r["plan"]]), len(man["games"]))
        changed = dict(files, **{"COMMUNITY_PLAN.json": "0" * 64})
        with self.assertRaisesRegex(ValueError, "community content.*differs: COMMUNITY_PLAN.json"):
            E.analysis_rows(self.mined_of(man, changed), man)
        with self.assertRaisesRegex(ValueError, "no hashes recorded"):
            E.analysis_rows(self.mined_of(man, None), man)

    def test_analyze_never_pools_designs_of_different_content(self):
        a = self.cpr_manifest()
        files = a["games"][0]["community_files"]
        b = self.cpr_manifest(dict(files, **{"notes_community.json": "f" * 64}))
        for g in b["games"]:
            g["id"], g["label"] = g["id"] + "x", g["label"].replace("000_", "900_")
        with tempfile.TemporaryDirectory() as td:
            pa, pb = Path(td) / "a.json", Path(td) / "b.json"
            pa.write_text(json.dumps(a), encoding="utf-8")
            pb.write_text(json.dumps(b), encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "2 different sets of community content files"):
                E.analysis_rows(self.mined_of(a, files), E._load_manifests([pa, pb]))
            self.assertTrue(E.analysis_rows(self.mined_of(a, files), E._load_manifests([pa])))


# ----------------------------------------------------------------- fix round 3: the record and the bundle (R2, R20)


class TestRecordAndBundle(Base):
    def test_the_plan_mode_seat_records_the_files_read(self):
        c = self.core()
        TestPlan.run_to_deploy(self, c)
        self.assertEqual(c.summary()["community_files"], C.community_files_sha(fresh=True))
        for kw in ({"mode": "general"}, {"mode": "off", "plan": False, "lessons": False}):
            self.assertNotIn("community_files", self.core(**kw).summary(), kw)

    def test_the_notes_file_hashed_is_the_one_read(self):
        """R2: notes_community.json is hashed where notes_view reads it (AGENT_BRIDGE_COMMUNITY_NOTES_FILE when set)."""
        p = self.tmp / "community_notes.json"
        p.write_text('{"notes": []}', encoding="utf-8")
        os.environ[NV.COMMUNITY_ENV] = str(p)
        self.assertEqual(C.community_file_paths()["notes_community.json"], p)
        want = hashlib.sha256(p.read_bytes()).hexdigest()
        self.assertEqual(C.community_files_sha(fresh=True)["notes_community.json"], want)
        self.assertEqual(C.community_file_paths()["COMMUNITY_PLAN.json"], HERE / "COMMUNITY_PLAN.json")

    def test_the_bundle_ships_the_plan_modes_files(self):
        sys.path.insert(0, str(HERE.parent))  # scripts/ (as test_build_mcpb reads it)
        import build_mcpb as B  # noqa: PLC0415

        names = {dst for _src, dst in B.staged_files()}
        for n in ("community_content.py", *C.COMMUNITY_FILES):
            self.assertIn(f"scripts/agent_bridge/{n}", B.SERVER_FILES, n)
            self.assertIn(f"scripts/agent_bridge/{n}", names, n)

    def test_the_plan_mode_without_its_content_is_counted(self):
        """R20: the plan mode asked for and community_content.py (or COMMUNITY_PLAN.json) not here: counted once a game
        (`community`), the start line as outside the mode, nothing stopped."""
        with mock.patch.object(C, "community_data", return_value=None):
            c = self.core()
            text = TestPlan.run_to_deploy(self, c)
            self.show(c, *action_case(2, 5))
        self.assertEqual(c.trigger_failures.get("community"), 1)
        self.assertIsNone(c.plan.seed)
        self.assertIn(G.GAME_START_LINE, text)

    def test_the_host_stops_when_the_plan_modes_content_is_not_whole(self):
        """R2 / R20 / the notes group's refused store: a plan-mode seat whose content is not whole stops `serve` before
        any game; whole, the hashes are printed and the host goes on."""
        argv = ["--token-file", str(self.tmp / "tok"), "serve", "--two-seats", "--community-seat", "p1",
                "--community-mode", "plan"]  # fmt: skip
        with (
            mock.patch.object(C, "community_problem", return_value="missing: COMBOS_COMMUNITY.json"),
            mock.patch.object(cli, "two_seat_sessions", side_effect=RuntimeError("no game")) as started,
            self.assertRaisesRegex(SystemExit, "plan community mode \\(player1\\) cannot run: missing"),
        ):
            cli.main(argv)
        self.assertFalse(started.called)
        out = io.TextIOWrapper(io.BytesIO(), encoding="utf-8")
        with (
            mock.patch.object(cli, "two_seat_sessions", side_effect=RuntimeError("no game")),
            contextlib.redirect_stdout(out),
            self.assertRaises(RuntimeError),
        ):
            cli.main(argv)
        out.flush()
        self.assertIn("community content: COMMUNITY_PLAN.json ", out.buffer.getvalue().decode("utf-8"))
        snap = {"path": "x.json", "error": "refused: note S7: when.cond 'nope' is not known"}
        with mock.patch.object(NV, "community_snapshot", return_value=snap):
            self.assertIn("refused", C.community_problem())

    def test_a_view_with_base_radii_changes_no_reply_of_the_released_seat(self):
        """Wiring for the notes group (R12): the view's new `base_r` on unit rows is read by the community tags only;
        the released seat's replies are byte for byte those of a view without it."""

        def with_r(c):
            orig = c.adapter.view

            def view(*a, **k):
                v = copy.deepcopy(orig(*a, **k))
                for u in v.get("units") or []:
                    u["base_r"] = 0.98
                return v

            c.adapter.view = view
            return c

        plain, radii = released_core(True, self), with_r(released_core(True, self))
        self.assertEqual(drive(self, plain), drive(self, radii))


# ------------------------------------------------------------------------------------------------ 8. the mining


class TestMine(unittest.TestCase):
    TRAIL = [
        {"kind": "community", "args": {"event": "start", "ids": ["P-griza-1", "S8"], "chars": 100}},
        {"kind": "community", "args": {"event": "cond_log", "tags": ["swift_vs_small"], "due": ["S13"]}},
        {"kind": "plan", "args": {"event": "round_line", "round": 2, "ids": ["S8"], "chars": 40}},
        {"kind": "plan", "args": {"event": "game_write", "round": 1}},
        {"kind": "community", "args": {"event": "combos", "ids": ["P-griza-8"], "chars": 300}},
        {"kind": "community", "args": {"event": "matchups", "ids": ["M14"], "chars": 70}},
        {"kind": "notes", "args": {"event": "timed", "id": "S13", "community": True, "chars": 90}},
        {"kind": "notes", "args": {"event": "timed", "id": "l1", "chars": 999}},
    ]

    def test_the_parts_and_the_ids(self):
        got = MG.community_chars(self.TRAIL)
        self.assertEqual(
            got,
            {"start": 100, "round_lines": 40, "combos": 300, "matchups": 70, "notes": 90, "total": 600,
             "ids": ["M14", "P-griza-1", "P-griza-8", "S13", "S8"]},
        )  # fmt: skip

    def test_none_without_community_rows(self):
        self.assertIsNone(MG.community_chars([self.TRAIL[1], self.TRAIL[3], self.TRAIL[7]]))

    def test_connector_measures_carry_it_only_when_shown(self):
        class G1:
            trail = [*self.TRAIL, {"kind": "act", "reply": "x"}]

        class G2:
            trail = [{"kind": "act", "reply": "x"}]

        with (
            mock.patch.object(MG, "_plan_events", return_value=[]),
            mock.patch.object(MG, "note_uptake", return_value=([], {})),
        ):
            self.assertEqual(MG.connector_measures(G1(), {})["community_chars"]["total"], 600)
            self.assertNotIn("community_chars", MG.connector_measures(G2(), {}))

    def test_community_notes_are_counted_apart_from_ours(self):
        """Fix round 3 (R30): our notes' uptake (notes_timed, notes_per_round) leaves the community notes out; they are
        counted apart (community_notes_timed / _per_round), absent for a seat shown none."""
        timed, per_round = MG.note_uptake(self.TRAIL)
        self.assertEqual([x["id"] for x in timed], ["l1"])
        self.assertEqual(per_round, {"None": 1})
        ctimed, cper = MG.note_uptake(self.TRAIL, community=True)
        self.assertEqual([x["id"] for x in ctimed], ["S13"])
        self.assertEqual(cper, {"None": 1})

        class G1:
            trail = [*self.TRAIL, {"kind": "act", "reply": "x"}]

        class G2:
            trail = [self.TRAIL[7], {"kind": "act", "reply": "x"}]

        with mock.patch.object(MG, "_plan_events", return_value=[]):
            m1, m2 = MG.connector_measures(G1(), {}), MG.connector_measures(G2(), {})
        self.assertEqual([x["id"] for x in m1["notes_timed"]], ["l1"])
        self.assertEqual([x["id"] for x in m1["community_notes_timed"]], ["S13"])
        self.assertEqual(m2["notes_timed"], m1["notes_timed"])
        self.assertNotIn("community_notes_timed", m2)
        self.assertNotIn("community_notes_per_round", m2)

    def test_the_summarys_community_files_reach_the_measures(self):
        """Fix round 3 (R2): summary.community_files (the plan-mode seat's) is carried to the connector measures."""

        class G1:
            trail = [{"kind": "act", "reply": "x"}]

        files = {n: "ab" * 32 for n in C.COMMUNITY_FILES}
        with mock.patch.object(MG, "_plan_events", return_value=[]):
            self.assertEqual(MG.connector_measures(G1(), {"summary": {"community_files": files}})["community_files"],
                             files)  # fmt: skip
            self.assertNotIn("community_files", MG.connector_measures(G1(), {"summary": {}}))


if __name__ == "__main__":
    unittest.main()
