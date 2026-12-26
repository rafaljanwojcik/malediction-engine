"""The strategy layer (owner-approved 2026-12-19) and the hints (docs/dev/agent_hints.md).

The strategy layer: a round card per Seeker with a STRATEGY entry, the full notes in `handbook <seeker>`, and the
per-Seeker hints its entry lists. Owner decision 2026-12-19: that layer is OFF unless AGENT_BRIDGE_STRATEGY=1
(`serve --strategy`, `mcp_server.py --strategy`); `--no-strategy` / AGENT_BRIDGE_NO_STRATEGY, the old switch, change
nothing. The GENERAL hints stay on either way (AGENT_BRIDGE_HINTS_OFF=general turns them off), so the recorded goldens
hold them.

python -m unittest scripts.agent_bridge.tests.test_strategy
"""

from __future__ import annotations

import contextlib
import copy
import io
import json
import lzma
import os
import sys
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import core as C  # noqa: E402
import decks  # noqa: E402
import record_fixtures as rf  # noqa: E402
from core import STRATEGY_CARD, STRATEGY_HEAD, STRATEGY_NOTE, Core, handbook_text, strategy_of  # noqa: E402
from test_core import VIEW, Fake, menu, prompt  # noqa: E402

GRIZA = strategy_of("griza")
# the hint lines' prefixes (risk lines, the play lines)
PREFIXES = ("NOTE: ", "LOW HEALTH: ", "NOTE (play): ")
# a Seeker with no STRATEGY entry, whichever that is as entries are added (the tests of "no entry" use it)
NO_ENTRY = next((k for k in sorted(decks.TAGS["decks"]) if k not in decks.STRATEGY), None)
# the round card's cap (the Griza card was trimmed under it in review)
CARD_CAP = 460


def view(rnd=2, seeker="griza", **kw):
    v = copy.deepcopy(VIEW)
    v["round"] = rnd
    if seeker is not None:
        v["me"]["seeker_key"] = seeker
    for k, x in kw.items():
        v[k] = x
    return v


def drop_sheet(text: str, key: str) -> str:
    """A reply less the Seeker's sheet (2026-12-24: every agent seat's first decision reply carries it, core.SHEET_HEAD
    and combos.sheet; the strategy layer's tests read the rest)."""
    import combos

    sheet = combos.sheet(key)
    return text.replace("\n" + C.SHEET_HEAD + "\n" + sheet, "") if sheet else text


def strip_notes(text: str) -> str:
    """A reply less the strategy card and every hint line (the hints share one budget across both groups, so with the
    per-Seeker group on, which general lines show may differ)."""
    return "\n".join(ln for ln in text.split("\n") if not ln.startswith((STRATEGY_CARD, *PREFIXES)))


class On(unittest.TestCase):
    """Each test runs with the switch on (whatever the environment says), unless it sets it itself."""

    def setUp(self):
        p = mock.patch.dict(os.environ, {"AGENT_BRIDGE_STRATEGY": "1"})
        p.start()
        self.addCleanup(p.stop)

    def only(self, *names):
        """Every hint but `names` off for this test (AGENT_BRIDGE_HINTS_OFF)."""
        p = mock.patch.dict(os.environ, {"AGENT_BRIDGE_HINTS_OFF": ",".join(n for n in C.HINTS if n not in names)})
        p.start()
        self.addCleanup(p.stop)

    def core(self, queue, v=None, **attrs):
        ad = Fake(queue)
        ad.view_data = v if v is not None else view()
        for k, x in attrs.items():
            setattr(ad, k, x)
        return Core(ad)


class TestData(unittest.TestCase):
    def test_strategy_json_is_what_decks_py_writes(self):
        self.assertEqual((HERE / "STRATEGY.json").read_text(encoding="utf-8"), decks.strategy_json())

    def test_entries(self):
        self.assertTrue(GRIZA)
        for key, e in decks.STRATEGY.items():
            self.assertIn(key, decks.TAGS["decks"], key)
            self.assertLessEqual(len(e["card"]), CARD_CAP, key)
            self.assertTrue(e["card"].rstrip().endswith(f"`handbook {key}`."), "the card's last sentence names it")
            risks = {n for n, h in C.HINTS.items() if h.group == "seeker" and h.kind == "risk"}
            plays = {n for n, h in C.HINTS.items() if h.group == "seeker" and h.kind == "play"}
            self.assertTrue(set(e["when"]) <= risks, key)
            self.assertTrue(set(e.get("plays") or []) <= plays, key)
            self.assertTrue(e["guide"] and all(isinstance(x, str) for x in e["guide"]), key)
        self.assertLess(len((HERE / "STRATEGY.json").read_bytes()), 12000)

    def test_the_hard_limits(self):
        # the owner's limits (2026-12-19): per Seeker at most 3 plays and 3 risks, at most 5 general hints, the round
        # card under 500 characters
        # every pushed line counts, the lookups' pointer (core.LOOKUP_HINT_ROWS) included
        general = [n for n, h in C.ALL_HINTS.items() if h.group == "general"]
        self.assertLessEqual(len(general), 5, general)
        # the orientation blocks (core.ORIENTATION_HINT_ROWS: twice a game, outside the reply's two lines) are not
        # among the per-decision 5; kept to one until the owner says otherwise
        self.assertLessEqual(len(C.ORIENTATION_HINT_ROWS), 1, list(C.ORIENTATION_HINT_ROWS))
        for key, e in decks.STRATEGY.items():
            self.assertLessEqual(len(e.get("plays") or []), 3, key)
            self.assertLessEqual(len(e.get("when") or []), 3, key)
            self.assertLess(len(e["card"]), 500, key)
        for h in C.ALL_HINTS.values():
            self.assertIn(h.kind, C.HINT_KINDS, h.name)

    def test_the_guide_and_card_lead_with_how_the_deck_wins(self):
        for key, e in decks.STRATEGY.items():
            heads = [ln for ln in e["guide"] if ln.endswith(":") and not ln.startswith("- ")]
            self.assertTrue(
                heads and heads[0].startswith("How her wins") or heads[0].startswith("How this deck wins"), key
            )
            card = e["card"]
            self.assertLess(card.index("lines"), card.index("What beats"), key)

    def test_every_guide_line_is_a_bullet_or_a_heading(self):
        # in the rendered handbook: after the title line, every non-blank line is a whole "- " sentence or a heading
        # ending in ":" (a line cut off mid-sentence, or left without its bullet, fails)
        for key in decks.STRATEGY:
            with mock.patch.dict(os.environ, {"AGENT_BRIDGE_STRATEGY": "1"}):
                notes = handbook_text(key).split(STRATEGY_HEAD + "\n", 1)[1]
            lines = notes.rstrip("\n").split("\n")
            self.assertTrue(lines[0])
            for ln in lines[1:]:
                if not ln:
                    continue
                ok = (ln.startswith("- ") and ln.endswith(".")) or (not ln.startswith("-") and ln.endswith(":"))
                self.assertTrue(ok, f"{key}: {ln!r}")

    def test_no_order_wording_and_no_enemy_names(self):
        # every entry, each against every other deck's cards and Seeker (the next Seekers are checked by this loop)
        for key, e in decks.STRATEGY.items():
            text = " ".join(e["guide"]) + " " + e["card"]
            for s in ("Count the enemy's cancels", "count on the one that helps you less", " you must ", " always "):
                self.assertNotIn(s, text, key)
            self.assertIn("play the position in front of you", text, key)
            own = set(decks.TAGS["decks"][key])
            for seeker, deck in decks.TAGS["decks"].items():
                if seeker != key:
                    for name in set(deck) - own:
                        self.assertNotIn(name, text, f"{key}: an enemy card or Seeker name: {name}")

    def test_decks_md_holds_no_strategy_text(self):
        dk = (HERE / "DECKS.md").read_text(encoding="utf-8")
        self.assertNotIn(GRIZA["card"], dk)
        self.assertNotIn(GRIZA["guide"][0], dk)


class TestHandbook(On):
    def test_griza_by_key_and_by_card_name(self):
        hb = handbook_text("griza")
        self.assertIn("## griza", hb)
        self.assertIn(STRATEGY_HEAD, hb)
        self.assertIn("\n".join(GRIZA["guide"]), hb)
        self.assertLess(hb.index("## griza"), hb.index(STRATEGY_HEAD), "after the deck guide")
        self.assertEqual(handbook_text("Griza, Lingering Wound"), hb)
        self.assertEqual(hb.count("\n## "), 1 + handbook_text("").count("\n## "), "no new ## section")

    def test_no_entry_no_notes(self):
        # every Seeker key: the notes exactly when it has an entry
        for s in list(decks.TAGS["decks"]) + [None, ""]:
            self.assertEqual(STRATEGY_HEAD in handbook_text(s), bool(s and s in decks.STRATEGY), s)

    def test_switch_off_is_the_old_text(self):
        on = handbook_text("griza")
        with mock.patch.dict(os.environ, {"AGENT_BRIDGE_STRATEGY": "0"}):
            off = handbook_text("griza")
        self.assertNotIn(STRATEGY_HEAD, off)
        self.assertNotIn(GRIZA["guide"][0], off)
        self.assertEqual(off, handbook_text("griza", strategy=False))
        self.assertTrue(on.startswith(off.rstrip("\n")))

    def test_session_handbook_uses_the_seats_seeker(self):
        from session import Session

        s = Session.__new__(Session)
        s.cfg = dict(me="player1", my_seeker="griza")
        s.core = None
        s.record_why = False
        self.assertEqual(s._call("handbook", {}), handbook_text("griza"))
        self.assertEqual(s._call("handbook", {"seeker": "Griza, Lingering Wound"}), handbook_text("griza"))

    def test_cli_handbook_passes_the_seeker(self):
        import cli

        seen = []
        with mock.patch.object(cli, "call", lambda port, fn, a, tf=None: seen.append((fn, a)) or "x"):
            for argv in (["handbook"], ["handbook", "griza"], ["handbook", "Griza,", "Lingering", "Wound"]):
                with contextlib.redirect_stdout(io.TextIOWrapper(io.BytesIO(), encoding="utf-8")):
                    cli.main(argv)  # main() reconfigures stdout
        self.assertEqual(
            seen,
            [("handbook", {}), ("handbook", {"seeker": "griza"}), ("handbook", {"seeker": "Griza, Lingering Wound"})],
        )

    def test_serve_switch_is_hidden_and_sets_the_variable(self):
        import cli

        with contextlib.redirect_stdout(io.StringIO()) as out, self.assertRaises(SystemExit):
            cli.main(["serve", "--help"])
        self.assertNotIn("strategy", out.getvalue())
        import tempfile

        for flag, on in (("--no-strategy", False), ("--strategy", True)):
            with tempfile.TemporaryDirectory() as tmp, mock.patch.dict(os.environ, {}):
                os.environ.pop("AGENT_BRIDGE_STRATEGY", None)  # the default: off
                argv = [
                    "--token-file", str(Path(tmp) / "tok"), "serve", "--no-game", flag, "--hints-off", "long_range"
                ]  # fmt: skip
                said = io.TextIOWrapper(io.BytesIO(), encoding="utf-8")
                with (
                    mock.patch.object(cli, "make_httpd", side_effect=RuntimeError("stop")),
                    contextlib.redirect_stdout(said),
                    self.assertRaises(RuntimeError),
                ):
                    cli.main(argv)
                # --no-strategy (the old switch) is accepted and changes nothing; --strategy turns the layer on
                self.assertEqual(os.environ.get("AGENT_BRIDGE_STRATEGY"), "1" if on else None, flag)
                self.assertEqual(C.strategy_on(), on, flag)
                self.assertEqual(C.hints_off(), {"long_range"})
                self.assertEqual(Core(Fake([])).strategy, on, flag)
            said.flush()
            self.assertNotIn(b"strateg", said.buffer.getvalue().lower(), "the host's own lines do not say the mode")


class TestRoundCard(On):
    def setUp(self):
        super().setUp()
        self.only()

    def test_once_per_round_after_the_facts(self):
        c = self.core([menu(1), menu(2), menu(3)])
        t1 = c.wait_for_turn(1)
        self.assertEqual(t1.count(STRATEGY_CARD), 1)
        self.assertTrue(t1.rstrip().endswith(STRATEGY_CARD + GRIZA["card"]), "the card closes the reply")
        self.assertLess(t1.index("DECISION #1"), t1.index(STRATEGY_CARD))
        c.adapter.queue.pop(0)
        t2 = c.wait_for_turn(1)
        self.assertNotIn(STRATEGY_CARD, t2)
        c.adapter.queue.pop(0)
        c.adapter.view_data = view(rnd=3)
        self.assertEqual(c.wait_for_turn(1).count(STRATEGY_CARD), 1, "the next round: again, once")
        # 'state full' in the same round does not repeat it
        self.assertNotIn(STRATEGY_CARD, c.state("full"))

    def test_round_one_has_two_slots(self):
        setup = prompt(1, "turn:placement:terrain_1", [{"code": "1", "label": "place"}])
        dep = prompt(2, "deploy_unit", [{"code": "1", "label": "deploy"}])
        c = self.core([setup, dep, menu(3), menu(4), menu(5)], view(rnd=1, phase="setup"))
        self.assertEqual(c.wait_for_turn(1).count(STRATEGY_CARD), 1, "the game's first prompt")
        c.adapter.queue.pop(0)
        c.adapter.view_data = view(rnd=1, phase="deploy")
        self.assertNotIn(STRATEGY_CARD, c.wait_for_turn(1))
        c.adapter.queue.pop(0)
        c.adapter.view_data = view(rnd=1, phase="action")
        self.assertEqual(c.wait_for_turn(1).count(STRATEGY_CARD), 1, "round 1's first activation-phase decision")
        c.adapter.queue.pop(0)
        c.adapter.view_data = view(rnd=1, phase="end_phase")
        self.assertNotIn(STRATEGY_CARD, c.wait_for_turn(1), "round 1's end phase: not again")
        c.adapter.queue.pop(0)
        c.adapter.view_data = view(rnd=2, phase="deploy")
        self.assertEqual(c.wait_for_turn(1).count(STRATEGY_CARD), 1, "round 2 from its first decision")

    def test_the_off_switch_survives_a_new_game_and_a_re_pair(self):
        from session import carry_numbering

        c = self.core([menu(1)], game_id="g1")
        c.strategy = False
        self.assertNotIn(STRATEGY_CARD, c.wait_for_turn(1))
        c.adapter.queue = [menu(2)]
        c.adapter.game_id = "g2"  # a new game in the same Core (Core._new_game)
        self.assertNotIn(STRATEGY_CARD, c.wait_for_turn(1))
        self.assertFalse(c.strategy)
        new = self.core([menu(3)], game_id="g2")
        carry_numbering(c, new)
        self.assertNotIn(STRATEGY_CARD, new.wait_for_turn(1))
        self.assertFalse(new.strategy)

    def test_only_a_seeker_with_an_entry(self):
        for sk in (NO_ENTRY, None):
            self.assertNotIn("STRATEGY", self.core([menu(1)], view(seeker=sk)).wait_for_turn(1), sk)

    def test_never_the_other_seats_seeker(self):
        v = view(seeker=NO_ENTRY)
        v["opp"]["seeker_key"] = "griza"
        v["opp"]["seeker"] = "Griza, Lingering Wound"
        self.assertNotIn(STRATEGY_CARD, self.core([menu(1)], v).wait_for_turn(1))

    def test_the_mod_path_names_the_seeker_by_its_card(self):
        # S267 (L): a TTS mod game learns the Seeker from the view; an older game side sends only the card name
        v = view(seeker=None)
        v["me"]["seeker"] = "Griza, Lingering Wound"
        c = self.core([menu(1)], v)
        self.assertIn(STRATEGY_CARD + GRIZA["card"], c.wait_for_turn(1))
        self.assertEqual(c.my_seeker, "griza")

    def test_a_reconnect_mid_round_does_not_repeat_it(self):
        d1, d2 = menu(1), menu(2)
        d1["link_epoch"], d2["link_epoch"] = 1, 2
        c = self.core([d1, d2])
        self.assertIn(STRATEGY_CARD, c.wait_for_turn(1))
        c.adapter.queue.pop(0)
        t = c.wait_for_turn(1)
        self.assertIn("RECONNECTED", t)
        self.assertNotIn(STRATEGY_CARD, t)

    def test_a_re_paired_core_of_the_same_game_does_not_repeat_it(self):
        from session import carry_numbering

        old = self.core([menu(1)], game_id="g1")
        self.assertIn(STRATEGY_CARD, old.wait_for_turn(1))
        new = self.core([menu(2)], game_id="g1")
        carry_numbering(old, new)
        self.assertNotIn(STRATEGY_CARD, new.wait_for_turn(1))
        # another game: its own card
        other = self.core([menu(3)], game_id="g2")
        carry_numbering(old, other)
        self.assertIn(STRATEGY_CARD, other.wait_for_turn(1))

    def test_a_new_game_in_the_same_core_shows_it_again(self):
        c = self.core([menu(1)], game_id="g1")
        self.assertIn(STRATEGY_CARD, c.wait_for_turn(1))
        c.adapter.queue = [menu(2)]
        c.adapter.game_id = "g2"
        self.assertIn(STRATEGY_CARD, c.wait_for_turn(1))

    def test_switch_off_no_text_anywhere(self):
        with mock.patch.dict(os.environ, {"AGENT_BRIDGE_STRATEGY": "0", "AGENT_BRIDGE_HINTS_OFF": "general"}):
            c = self.core([menu(1), menu(2)], v=self._all_triggers_view())
            self.assertFalse(c.strategy)
            t = c.wait_for_turn(1) + c.state("full")
        self.assertNotIn("STRATEGY", t)
        self.assertNotIn(STRATEGY_NOTE, t)
        # the hints ask nothing; the one read left is S275's no-roll and forced-movement facts, which are on whatever
        # the switches say (this view holds a unit at half health or less) and ask once for the public state
        self.assertEqual(c.adapter.queries, [("deck", {"name": "enemy"})], "no hint asks for the enemy deck")
        # and the very reply a seat whose Seeker has no entry reads
        with mock.patch.dict(os.environ, {"AGENT_BRIDGE_STRATEGY": "0", "AGENT_BRIDGE_HINTS_OFF": "general"}):
            v2 = self._all_triggers_view()
            v2["me"]["seeker_key"] = NO_ENTRY
            c2 = self.core([menu(1), menu(2)], v=v2)
            t2 = c2.wait_for_turn(1) + c2.state("full")
        # (2026-12-24) each seat's first reply carries its own Seeker's sheet; the rest is the same
        self.assertEqual(drop_sheet(t, "griza"), drop_sheet(t2, NO_ENTRY))

    @staticmethod
    def _all_triggers_view():
        v = TestTriggers.base(rnd=12)
        v["units"][0].update(carrier=True, hp=4, max_hp=9)
        return v


class TestTriggers(On):
    def setUp(self):
        super().setUp()
        self.only("last_round_claims")

    @staticmethod
    def base(rnd=2):
        v = view(rnd=rnd)
        v["me"]["echo"] = 1
        v["me"]["hand"] = [{"card": "Rush of Salvation", "type": "swift", "cost": 3}]
        v["me"]["mastery"], v["opp"]["mastery"] = 20, 25
        v["clock"] = {
            "first_short": "both",
            "both_short_round": 13,
            "me": {"short_round": 13, "deck": 1},
            "opp": {"short_round": 13, "deck": 2},
        }
        v["race"] = {"me": {"claims": [{"husk": "husk_1", "by": ["M1"], "denied_by": []}]}, "opp": {"claims": []}}
        v["husks"] = [{"id": "husk_1", "x": 0, "z": 0, "mine": ["M1"], "theirs": []}]
        return v

    PILES = {
        "piles": True,
        "standard": True,
        "cards": [
            {"card": "Twin Flames", "n": 3, "left": 2},
            {"card": "Liastrum Discharge", "n": 3, "left": 0},
            {"card": "Neutralizing Ward", "n": 2, "left": 2},
        ],
        "reuse": [
            {
                "effect": "Runefold Acquisition",
                "pile": "its",
                "cards": [{"card": "Liastrum Discharge", "n": 1}, {"card": "Liastrum Stride", "n": 2}],
                "n": 3,
            }
        ],
    }

    def notes(self, v, d=None, piles=None, c=None):
        c = c or self.core([d or menu(1)], v, query_reply={"deck": piles if piles is not None else self.PILES})
        t = c.wait_for_turn(1)
        return [ln[len(STRATEGY_NOTE) :] for ln in t.split("\n") if ln.startswith(STRATEGY_NOTE)], c

    # ---- last_round_claims
    def test_last_round_claims_fires(self):
        notes, _ = self.notes(self.base(rnd=12), d=prompt(1, "end_phase_claim", [{"code": "1", "label": "pass"}]))
        self.assertEqual(
            notes,
            [
                "last round by the deck clock (no extra draws counted; the R13 Refresh ends the game; BOTH short at "
                "the R13 Refresh: the player with more mastery then wins, equal mastery is a draw (mastery now: you "
                "20, enemy 25)): mastery you 20, enemy 25, as things stand you lose; husk claims in reach (+10 each, "
                "one claim per unit): you husk_1 (M1 now); the enemy none; the most you can claim: 1, the enemy: 0"
            ],
        )

    def test_last_round_claims_one_claim_per_unit(self):
        # review blocker: M2 alone can reach two husks; it claims one (Endgame.can_claim_relic step 6): 30 to 35 stays
        # a loss, so no line; a second claimer makes it 40 to 35
        d = prompt(1, "end_phase_claim", [{"code": "1", "label": "pass"}])
        v = self.base(rnd=12)
        v["me"]["mastery"], v["opp"]["mastery"] = 20, 35
        v["clock"] = {"first_short": "me", "margin_rounds": 1, "me": {"short_round": 13}, "opp": {"short_round": 14}}
        v["race"]["me"]["claims"] = [
            {"husk": "husk_1", "by": ["M2"], "denied_by": []},
            {"husk": "husk_2", "by": ["M2"], "denied_by": []},
        ]
        v["husks"] = []
        self.assertEqual(self.notes(v, d=d)[0], [])
        self.assertEqual(Core._claims({"h1": ["M2"], "h2": ["M2"]}), 1)
        self.assertEqual(Core._claims({"h1": ["M2", "M3"], "h2": ["M2"]}), 2)
        self.assertEqual(Core._claims({}), 0)
        v["race"]["me"]["claims"][0]["by"] = ["M2", "M3"]
        got = self.notes(v, d=d)[0]
        self.assertEqual(len(got), 1)
        self.assertTrue(got[0].endswith("the most you can claim: 2, the enemy: 0"), got)

    def test_last_round_claims_a_contested_husk_counts_for_one_side(self):
        # both sides can reach husk_2 after moves: each alone could take it (+10 either way), never both at once
        d = prompt(1, "end_phase_claim", [{"code": "1", "label": "pass"}])
        v = self.base(rnd=12)
        v["me"]["mastery"], v["opp"]["mastery"] = 20, 20
        v["race"]["me"]["claims"] = []
        v["husks"] = [{"id": "husk_2", "x": 0, "z": 0, "could": ["E3", "M2"]}]
        got = self.notes(v, d=d)[0]
        self.assertEqual(len(got), 1, "either claim alone changes a draw")

    def test_last_round_claims_one_deck_short_first(self):
        d = prompt(1, "end_phase_claim", [{"code": "1", "label": "pass"}])
        # the enemy short first at R13: 20 to 25 is a win there whatever the claims (the clock line's rule)
        v = self.base(rnd=12)
        v["clock"] = {"first_short": "opp", "margin_rounds": 1, "me": {"short_round": 14}, "opp": {"short_round": 13}}
        self.assertEqual(self.notes(v, d=d)[0], [])
        # you short first at R13: 25 to 20 is a loss there; one claim (35) changes nothing
        v = self.base(rnd=12)
        v["me"]["mastery"], v["opp"]["mastery"] = 25, 20
        v["clock"] = {"first_short": "me", "margin_rounds": 1, "me": {"short_round": 13}, "opp": {"short_round": 14}}
        self.assertEqual(self.notes(v, d=d)[0], [])
        # ... but at 30 one claim makes 40 and ahead at this End Phase: the game ends before the Refresh
        v["me"]["mastery"] = 30
        notes = self.notes(v, d=d)[0]
        self.assertEqual(
            notes,
            [
                "last round by the deck clock (no extra draws counted; the R13 Refresh ends the game; you come up "
                "short first, 1 Refresh(es) before the enemy: that Refresh loses unless an End Phase before it ends "
                "the game (40 or more and ahead)): mastery you 30, enemy 20, as things stand you lose; husk claims in "
                "reach (+10 each, one claim per unit): you husk_1 (M1 now); the enemy none; the most you can claim: "
                "1, the enemy: 0"
            ],
        )
        # R13 is the enemy's own short Refresh, not the end: no line at R13 when you are short at R14
        v = self.base(rnd=13)
        v["clock"] = {"first_short": "opp", "margin_rounds": 1, "me": {"short_round": 15}, "opp": {"short_round": 14}}
        v["me"]["mastery"], v["opp"]["mastery"] = 20, 31
        v["race"]["opp"]["claims"] = [{"husk": "husk_9", "by": ["E2"], "denied_by": []}]
        self.assertEqual(len(self.notes(v, d=d)[0]), 1, "the enemy at 31: a claim of its own reaches 41 and wins")

    def test_last_round_claims_negations(self):
        d = prompt(1, "end_phase_claim", [{"code": "1", "label": "pass"}])
        self.assertEqual(self.notes(self.base(rnd=11), d=d)[0], [], "not the last round")
        v = self.base(rnd=12)
        v["me"]["mastery"] = 0
        self.assertEqual(self.notes(v, d=d)[0], [], "one claim does not change the result (0 to 25)")
        v = self.base(rnd=12)
        v["race"]["me"]["claims"][0]["denied_by"] = ["E1"]
        self.assertEqual(self.notes(v, d=d)[0], [], "a denied claim is not in reach")

    def test_last_round_claims_after_moves_and_the_enemy_side(self):
        v = self.base(rnd=12)
        v["me"]["mastery"], v["opp"]["mastery"] = 25, 20
        v["race"]["me"]["claims"] = []
        v["husks"] = [{"id": "husk_2", "x": 0, "z": 0, "could": ["E3", "M2"]}]
        d = prompt(1, "end_phase_claim", [{"code": "1", "label": "pass"}])
        self.assertEqual(
            self.notes(v, d=d)[0],
            [
                "last round by the deck clock (no extra draws counted; the R13 Refresh ends the game; BOTH short at "
                "the R13 Refresh: the player with more mastery then wins, equal mastery is a draw (mastery now: you "
                "25, enemy 20)): mastery you 25, enemy 20, as things stand you win; husk claims in reach (+10 each, "
                "one claim per unit): you husk_2 (M2 after moves); the enemy husk_2 (E3 after moves); the most you "
                "can claim: 1, the enemy: 1"
            ],
        )

    def test_no_notes_once_the_game_is_over(self):
        v = view(phase="game_over")
        v["units"][0].update(carrier=True, hp=4, max_hp=9)
        v["me"]["echo"] = 1
        v["me"]["hand"] = [{"card": "Rush of Salvation", "type": "swift", "cost": 3}]
        c = self.core([menu(1)], v, query_reply={"deck": self.PILES})
        t = c.wait_for_turn(1)
        self.assertNotIn(STRATEGY_NOTE, t)
        self.assertNotIn(STRATEGY_CARD, t)

    def test_direct_damage_leaves_legacies_out(self):
        tags = decks.TAGS["cards"]
        self.assertIn("damage_direct", tags["Ihreniv"]["tags"])
        self.assertNotIn("Ihreniv", C.direct_damage_cards())
        self.assertIn("Twin Flames", C.direct_damage_cards())

    def test_a_seeker_without_the_hint_gets_no_line(self):
        # proxy_attack is Griza's (group seeker): a seat with no entry in the same position gets nothing of it
        self.only("proxy_attack")
        v = view(seeker=NO_ENTRY)
        v["me"]["best_shots"] = {"shots": [SM_SHOT]}
        c = self.core([menu(1)], v)
        self.assertEqual(hint_lines(c.wait_for_turn(1)), [])
        v["me"]["seeker_key"] = "griza"
        self.assertEqual(len(hint_lines(self.core([menu(1)], v).wait_for_turn(1))), 1)
        # the strategy switch off: the seeker group off
        with mock.patch.dict(os.environ, {"AGENT_BRIDGE_STRATEGY": "0"}):
            self.assertEqual(hint_lines(self.core([menu(1)], v).wait_for_turn(1)), [])


SM_SHOT = {"unit": "M1", "target": "E1", "through": "M2", "skill": "Spirit Master", "via": "now", "kind": "melee",
           "n": 2, "hit": 75, "kill": 60, "mean": 6, "worth": 4, "ev": 2.4}  # fmt: skip


# REAL fixtures: decisions, views and the game side's own `deck enemy` answers captured from headless Griza vs
# Polinore games (scratchpad capture2.py), each with the lines every hint gives on it alone (read by a person)
REAL = json.loads(
    lzma.decompress((Path(__file__).resolve().parent / "fixtures" / "strategy_real.json.xz").read_bytes()).decode()
)


def real_core(r: dict, hint: str) -> Core:
    with mock.patch.dict(os.environ, {"AGENT_BRIDGE_HINTS_OFF": ",".join(n for n in C.HINTS if n != hint)}):
        ad = Fake([r["decision"]])
        ad.view_data = copy.deepcopy(r["view"])
        ad.query_reply = {"deck": r.get("deck_enemy") or {}}
        c = Core(ad)
        c.strategy = True
        c._t = c.wait_for_turn(1)
    return c


LOW = "LOW HEALTH: "


def lows(text: str) -> list:
    return [ln for ln in text.split("\n") if ln.startswith(LOW)]


class TestLowHealth(On):
    def setUp(self):
        super().setUp()
        self.only("low_health")

    """The general LOW HEALTH fact (owner decision 2026-12-19): every seat and Seeker, the strategy switch either way.
    Real fixtures: tests/fixtures/strategy_real.json, captured from headless Griza vs Polinore games (the decision, the
    view and the game side's own `deck enemy` answer)."""

    PILES = {
        "piles": True,
        "standard": True,
        "cards": [
            {"card": "Twin Flames", "n": 3, "left": 2},
            {"card": "Liastrum Discharge", "n": 3, "left": 0},
            {"card": "Neutralizing Ward", "n": 2, "left": 2},
        ],
        "reuse": [
            {
                "effect": "Runefold Acquisition",
                "pile": "its",
                "cards": [{"card": "Liastrum Discharge", "n": 1}, {"card": "Liastrum Stride", "n": 2}],
                "n": 3,
            }
        ],
    }

    def run1(self, v, piles=None, d=None, c=None, seeker="griza"):
        c = c or self.core([d or menu(1)], v, query_reply={"deck": self.PILES if piles is None else piles})
        return lows(c.wait_for_turn(1)), c

    def test_the_real_view_and_deck_answer(self):
        r = REAL["low"]
        c = self.core([r["decision"]], copy.deepcopy(r["view"]), query_reply={"deck": r["deck_enemy"]})
        got = lows(c.wait_for_turn(1))
        self.assertEqual(got, r["expect"]["low_health"])
        self.assertTrue(got)
        self.assertEqual(c.adapter.queries, [("deck", {"name": "enemy"})])
        self.assertEqual(c.summary()["trigger_failures"], {})

    def test_every_seeker_and_the_switch_off(self):
        r = REAL["low"]
        for sk, env in ((NO_ENTRY, "1"), ("griza", "0"), (NO_ENTRY, "0")):
            v = copy.deepcopy(r["view"])
            v["me"]["seeker_key"] = sk
            with mock.patch.dict(os.environ, {"AGENT_BRIDGE_STRATEGY": env}):
                c = self.core([r["decision"]], v, query_reply={"deck": r["deck_enemy"]})
                self.assertEqual(lows(c.wait_for_turn(1)), r["expect"]["low_health"], (sk, env))

    def test_fires_on_a_constructed_view(self):
        v = view()
        v["units"][0].update(carrier=True, hp=4, max_hp=9)
        self.assertEqual(
            self.run1(v)[0],
            [
                "LOW HEALTH: carrier M1 at 4/9; the enemy can still deal damage without an attack roll (2 still to "
                "come (its printed list less the copies seen): Twin Flames x2; 1 reachable in its discard: Liastrum Discharge)"
            ],
        )

    def test_negations(self):
        v = view()
        v["units"][0].update(carrier=True, hp=5, max_hp=9)  # above half
        self.assertEqual(self.run1(v)[0], [])
        v["units"][0].update(carrier=False, hp=4, max_hp=9)  # not a carrier, not the Seeker
        self.assertEqual(self.run1(v)[0], [])
        v["units"][0].update(seeker=True)
        none_left = {"piles": True, "standard": True, "cards": [{"card": "Twin Flames", "n": 3, "left": 0}]}
        self.assertEqual(self.run1(v, piles=none_left)[0], [], "nothing without a roll still to come or in reach")
        self.assertEqual(self.run1(v, piles={"error": "the game is busy"})[0], [], "nothing known: no line")
        v["units"][0].update(hp=0, wail=True)  # a Spirit in its Last Wail: no longer a unit to protect
        self.assertEqual(self.run1(v)[0], [])
        self.assertEqual(self.run1(view(phase="game_over"))[0], [])

    def test_unknown_list_and_untagged_cards_never_say_none(self):
        v = view()
        v["units"][0].update(seeker=True, hp=7, max_hp=14)
        got = self.run1(v, piles={"piles": True, "standard": False, "reuse": []})[0]
        self.assertEqual(
            got,
            [
                "LOW HEALTH: your Seeker M1 at 7/14; the enemy may deal damage without an attack roll (its deck list is "
                "unknown, so what is still to come cannot be counted; the count covers the printed standard decks' "
                "cards only)"
            ],
        )
        piles = copy.deepcopy(self.PILES)
        piles["reuse"][0]["cards"].append({"card": "Some Custom Spell", "n": 1})
        got = self.run1(v, piles=piles)[0]
        self.assertIn("some of its cards are outside the classification", got[0])
        self.assertIn("counted: 2 still to come", got[0])
        for g in got:
            self.assertNotIn("none", g)

    def test_enemy_units_on_the_table(self):
        v = view()
        v["units"][0].update(carrier=True, hp=4, max_hp=9)
        v["units"][1]["card"] = "Revalis Penitent"  # tagged damage_direct (Noxious Fumes: no attack roll)
        none_left = {"piles": True, "standard": True, "cards": [{"card": "Twin Flames", "n": 3, "left": 0}]}
        self.assertEqual(
            self.run1(v, piles=none_left)[0],
            [
                "LOW HEALTH: carrier M1 at 4/9; the enemy can still deal damage without an attack roll (on the table: "
                "E1 (Revalis Penitent))"
            ],
        )
        # the piles unknown, the table known: said, with what is not known
        got = self.run1(v, piles={"error": "busy"})[0]
        self.assertIn("its piles are not available now", got[0])
        self.assertIn("on the table: E1 (Revalis Penitent)", got[0])

    def test_once_a_round_and_again_when_worse(self):
        v = view()
        v["units"][0].update(carrier=True, hp=4, max_hp=9)
        c = self.core([menu(i) for i in range(1, 6)], v, query_reply={"deck": self.PILES})
        self.assertEqual(len(lows(c.wait_for_turn(1))), 1)
        c.adapter.queue.pop(0)
        self.assertEqual(lows(c.wait_for_turn(1)), [], "the same round, nothing worse")
        c.adapter.queue.pop(0)
        v = copy.deepcopy(v)
        v["units"][0]["hp"] = 3
        c.adapter.view_data = v
        self.assertEqual(len(lows(c.wait_for_turn(1))), 1, "its health dropped")
        c.adapter.queue.pop(0)
        v = copy.deepcopy(v)
        v["round"] = 3
        c.adapter.view_data = v
        self.assertEqual(lows(c.wait_for_turn(1)), [], "the next round, still true and no worse: no line")
        c.adapter.queue.pop(0)
        piles = copy.deepcopy(self.PILES)
        piles["cards"][0]["left"] = 3
        c.adapter.query_reply = {"deck": piles}
        v = copy.deepcopy(v)
        v["opp"]["hand_size"] = 5  # (the facts are read again when the enemy's public state moved)
        c.adapter.view_data = v
        self.assertEqual(len(lows(c.wait_for_turn(1))), 1, "more damage can reach it")
        self.assertEqual(c.summary()["hints"], {"low_health": 3})

    def test_a_raising_query_is_counted_not_shown_and_not_sent_again_this_round(self):
        v = view()
        v["units"][0].update(carrier=True, hp=4, max_hp=9)
        c = self.core([menu(1), menu(2)], v)
        calls = []

        def boom(op, **kw):
            calls.append(op)
            raise RuntimeError("the link broke")

        c.adapter.query = boom
        t = c.wait_for_turn(1)
        c.adapter.queue.pop(0)
        t += c.wait_for_turn(1)
        self.assertEqual(lows(t), [])
        self.assertNotIn("the link broke", t)
        self.assertEqual(calls, ["deck"])
        self.assertEqual(c.summary()["trigger_failures"], {"low_health": 1})

    def test_a_raising_strategy_trigger_is_counted(self):
        c = self.core([menu(1)], view())
        self.only("one_defeat_to_40")
        with mock.patch.object(Core, "_hint_one_defeat_to_40", side_effect=KeyError("x")):
            t = c.wait_for_turn(1)
        self.assertNotIn(STRATEGY_NOTE, t)
        self.assertEqual(c.summary()["trigger_failures"], {"one_defeat_to_40": 1})
        # the session record carries it
        import tempfile

        from session import Session

        with tempfile.TemporaryDirectory() as tmp:
            s = Session.__new__(Session)
            s.cfg, s.seat, s.core = {"workdir": tmp}, None, c
            s._trail("wait_for_turn", {}, "x")
            row = json.loads((Path(tmp) / "agent_trail.jsonl").read_text(encoding="utf-8"))
        self.assertEqual(row["trigger_failures"], {"one_defeat_to_40": 1})


class TestTriageFixes(On):
    def test_a_default_pass_is_not_a_standing_order(self):
        c = self.core([menu(1)])
        c.order_notes = ["passed a quiet point after your carrier was damaged: M1 (-3: a spell) (x castable then)"]
        t = c.wait_for_turn(1)
        self.assertNotIn("STANDING ORDERS DID", t)
        self.assertIn("BY DEFAULT (no order of yours; the bridge's built-in behaviour): passed a quiet point", t)
        c2 = self.core([menu(1)])
        c2.order_notes = ["declined Rush of Salvation"]
        self.assertIn("STANDING ORDERS DID: declined Rush of Salvation", c2.wait_for_turn(1))

    def test_a_moved_carriers_husk_spot_is_shown_again(self):
        def v_at(x):
            v = view(seeker=NO_ENTRY)
            v["race"] = {
                "me": {"carriers": []},
                "opp": {
                    "carriers": [
                        {
                            "key": "M1D--hp10",
                            "text": f"M1 carrier: defeat = enemy +6, you -10; if it falls, a husk at ({x},2): ...",
                        }
                    ]
                },
            }
            return v

        c = self.core([menu(1), menu(2), menu(3)], v_at(1))
        self.assertIn("a husk at (1,2)", c.wait_for_turn(1))
        c.adapter.queue.pop(0)
        c.adapter.view_data = v_at(5)
        self.assertIn("a husk at (5,2)", c.wait_for_turn(1), "the carrier moved: its spot again")
        c.adapter.queue.pop(0)
        c.adapter.view_data = v_at(5.2)
        self.assertNotIn("CARRIERS", c.wait_for_turn(1), "the same spot to the inch: as before")

    def test_events_across_a_round_turn_say_their_span(self):
        c = self.core([menu(1), menu(2)], view(rnd=5))
        c.wait_for_turn(1)
        c.adapter.queue.pop(0)
        c.adapter.view_data = view(rnd=6)
        c.events = ["[OPP] E1 (Gargoyle): move, attack M1"]
        t = c.wait_for_turn(1)
        self.assertIn("EVENTS (since your last reply, in R5: in order through the end of R5 into R6):", t)
        self.assertIn("  -- now R6 --", t)
        self.assertLess(t.index("=== ROUND 6"), t.index("EVENTS (since"))
        # within a round: the plain header
        c2 = self.core([menu(1), menu(2)], view(rnd=5))
        c2.wait_for_turn(1)
        c2.adapter.queue.pop(0)
        c2.events = ["[OPP] E1 (Gargoyle): move"]
        t2 = c2.wait_for_turn(1)
        self.assertIn("EVENTS:\n  [OPP] E1 (Gargoyle): move", t2)
        self.assertNotIn("-- now R", t2)


class TestRealViews(On):
    """Every hint on every REAL captured view: the lines it gives there alone (a regression pin over real inputs); each
    hint fires on the view captured for it, and the decision hints stay silent on a plain real action menu."""

    def test_every_hint_on_every_real_view(self):
        for k, r in REAL.items():
            for hint in C.HINTS:
                with self.subTest(view=k, hint=hint):
                    c = real_core(r, hint)
                    got = [ln for ln in c._t.split("\n") if ln.startswith(PREFIXES)]
                    self.assertEqual(got, r["expect"][hint])
                    self.assertEqual(c.summary()["trigger_failures"], {})

    # last_round_claims: no capture reached a last round with a claim in reach (its real view is silent); its firing
    # cases are the constructed views of TestTriggers
    NO_REAL_FIRING = {"last_round_claims"}

    def test_each_hint_fires_on_its_real_view(self):
        fired = {r["hint"] for r in REAL.values() if r["hint"] and r["expect"][r["hint"]]}
        self.assertEqual(fired, set(C.HINTS) - self.NO_REAL_FIRING)

    def test_each_hint_has_a_real_view_it_is_silent_on(self):
        for hint in C.HINTS:
            self.assertTrue(any(not r["expect"][hint] for r in REAL.values()), hint)


class TestS270ViewFields(On):
    """The Lua side's S270 fields on REAL captured views: BEST SHOTS / GAINS rows with Protection absorbers, the
    BEST SHOTS legend, me.exposure_note."""

    def full(self, key):
        r = REAL[key]
        self.only()
        c = self.core([r["decision"]], copy.deepcopy(r["view"]), query_reply={"deck": r.get("deck_enemy") or {}})
        return c.wait_for_turn(1)

    def test_absorbers_and_the_legend(self):
        t = self.full("bs_absorb")
        bs = next(ln for ln in t.split("\n") if ln.startswith("BEST SHOTS"))
        shots = REAL["bs_absorb"]["view"]["me"]["best_shots"]["shots"]
        g = next(x for x in shots if x.get("absorbers"))
        want = (
            f"kill {g['kill']}% while {', '.join(g['absorbers'])} {'absorbs' if len(g['absorbers']) == 1 else 'absorb'} "
            f"({g['kill_unabsorbed']}% if not)"
        )
        self.assertIn(f"{g['unit']} ", bs)
        self.assertIn(want, bs)
        self.assertEqual(bs.count(REAL["bs_absorb"]["view"]["me"]["best_shots"]["legend"]), 1)
        plain = next(i for i, x in enumerate(shots) if not x.get("absorbers"))
        self.assertNotIn("while", bs.split(": ", 1)[1].split(" | ")[plain], "a row with no absorbers: the plain figure")

    def test_gains_row_with_absorbers(self):
        g = dict(REAL["bs_absorb"]["view"]["me"]["best_shots"]["shots"][0])
        g["kill"], g["kill_unabsorbed"], g["absorbers"] = 20, 45, ["E4", "E5"]
        line = Core._gains_line([g], [])
        self.assertIn("kill 20% while E4, E5 absorb (45% if not)", line)

    def test_the_exposure_note_once_after_the_exposure_line(self):
        t = self.full("exp_note")
        note = REAL["exp_note"]["view"]["me"]["exposure_note"]
        lines = t.split("\n")
        self.assertEqual(t.count(note), 1)
        self.assertTrue(lines[lines.index(note) - 1].startswith("EXPOSURE ("))


class TestHintRegistry(unittest.TestCase):
    def test_the_doc_holds_the_registry_table(self):
        doc = (HERE.parents[1] / "docs" / "dev" / "agent_hints.md").read_text(encoding="utf-8")
        self.assertIn(C.hints_table_md(), doc, "docs/dev/agent_hints.md: refresh the table from core.hints_table_md()")

    def test_every_hint_has_its_function_and_a_sane_row(self):
        for name, h in C.HINTS.items():
            self.assertEqual(h.name, name)
            self.assertTrue(callable(getattr(Core, "_hint_" + name, None)), name)
            self.assertIn(h.group, ("general", "seeker"))
            self.assertIn(h.tier, ("early", "decision"))
            self.assertTrue(h.cap_round >= 1 and h.cap_game >= h.cap_round, name)
        self.assertEqual(
            sorted(n for n in dir(Core) if n.startswith("_hint_") and n != "_hint_lines"),
            sorted("_hint_" + n for n in C.HINTS),
            "a _hint_ function without its registry row",
        )

    def test_the_mcp_server_takes_both_switches(self):
        import mcp_server

        for argv in (
            ["--strategy", "--hints-off", "long_range,deck_clock"],
            ["--no-strategy", "--hints-off=long_range,deck_clock"],
            ["--hints-off=long_range,deck_clock"],
        ):
            with (
                mock.patch.dict(os.environ, {}),
                mock.patch.object(mcp_server, "Server") as srv,
                mock.patch.object(sys, "stdout", io.TextIOWrapper(io.BytesIO(), encoding="utf-8")),
                mock.patch.object(sys, "stdin", io.TextIOWrapper(io.BytesIO(), encoding="utf-8")),
            ):
                os.environ.pop("AGENT_BRIDGE_STRATEGY", None)  # the default: off
                mcp_server.main(argv)
                self.assertEqual(C.hints_off(), {"long_range", "deck_clock"})
                self.assertEqual(C.strategy_on(), "--strategy" in argv, argv)
                srv.assert_called_once()

    def test_the_run_time_switch(self):
        with mock.patch.dict(os.environ, {"AGENT_BRIDGE_HINTS_OFF": "general"}):
            os.environ.pop("AGENT_BRIDGE_STRATEGY", None)
            c = Core(Fake([]))
            c.my_seeker = "griza"
            # the per-Seeker layer is off by default (owner, 2026-12-19): with the general group off, nothing runs
            self.assertFalse(c.strategy)
            self.assertEqual(c._hints_active(), [])
            c.strategy = True
            self.assertEqual({C.HINTS[n].group for n in c._hints_active()}, {"seeker"})
        with mock.patch.dict(os.environ, {"AGENT_BRIDGE_HINTS_OFF": "low_health, long_range"}):
            act = c._hints_active()
            self.assertNotIn("low_health", act)
            self.assertNotIn("long_range", act)
            self.assertIn("one_defeat_to_40", act)
        c.strategy = False
        with mock.patch.dict(os.environ, {"AGENT_BRIDGE_HINTS_OFF": ""}):
            self.assertEqual({C.HINTS[n].group for n in c._hints_active()}, {"general"})


class TestHintEngine(On):
    """The engine: at most two lines a reply, highest priority first; three risks a round; a fact not shown by the
    end of its round is dropped and fires again only when it becomes true again or worse; edge-triggered."""

    def busy_view(self, rnd=12):
        v = view(rnd=rnd)
        v["units"][0].update(carrier=True, hp=4, max_hp=9, engaged=False, defeat="defeat: enemy +6, you -10", x=0, z=0)
        v["units"][1].update(defeat="defeat: you +4", x=8, z=8)
        v["units"].append(
            {"id": "M2", "card": "Knight", "mine": True, "hp": 10, "max_hp": 10, "x": 4, "z": 4, "engaged": True,
             "defeat": "defeat: enemy +5", "exposure": {"text": "E1 melee x1, E2 melee x1 = 2"}}
        )  # fmt: skip
        v["me"]["mastery"], v["opp"]["mastery"] = 36, 36
        return v

    def test_two_a_reply_by_priority_three_risks_a_round_then_dropped(self):
        self.only("low_health", "one_defeat_to_40", "lone_engager")
        v = self.busy_view()
        v["units"][2].update(seeker=True, hp=4, engaged=False)  # a second low unit: four risk facts in all
        v["units"].append(
            {"id": "M3", "card": "Knight", "mine": True, "hp": 10, "max_hp": 10, "x": 5, "z": 5, "engaged": True,
             "defeat": "defeat: enemy +5", "exposure": {"text": "E1 melee x1, E2 melee x1 = 2"}}
        )  # fmt: skip
        c = self.core([menu(i) for i in range(1, 6)], v, query_reply={"deck": TestLowHealth.PILES})
        h1 = hint_lines(c.wait_for_turn(1))
        self.assertEqual(len(h1), 2)
        self.assertTrue(all(x.startswith("LOW HEALTH: ") for x in h1), "the two 100s first")
        c.adapter.queue.pop(0)
        h2 = hint_lines(c.wait_for_turn(1))
        self.assertEqual(len(h2), 1, "three risks a round: the third")
        self.assertIn("one defeat of", h2[0], "then one_defeat_to_40 (95); lone_engager (60) loses")
        c.adapter.queue.pop(0)
        self.assertEqual(hint_lines(c.wait_for_turn(1)), [], "the round's risks are spent")
        self.assertEqual(c.summary()["hints_by_kind"], {"risk": 3, "play": 0})
        # the next round: the dropped fact does not come back while unchanged
        c.adapter.queue.pop(0)
        v2 = copy.deepcopy(v)
        v2["round"] = 13
        c.adapter.view_data = v2
        self.assertEqual(hint_lines(c.wait_for_turn(1)), [], "no fact became true or worse")

    def test_edge_triggered(self):
        self.only("one_defeat_to_40")
        v = view()
        v["opp"]["mastery"] = 36
        v["units"][0]["defeat"] = "defeat: enemy +5"
        c = self.core([menu(i) for i in range(1, 6)], v)
        self.assertEqual(len(hint_lines(c.wait_for_turn(1))), 1)
        c.adapter.queue.pop(0)
        self.assertEqual(hint_lines(c.wait_for_turn(1)), [])
        self.assertEqual(c.summary()["hints"], {"one_defeat_to_40": 1})


def hint_lines(text: str) -> list:
    return [ln for ln in text.split("\n") if ln.startswith(PREFIXES)]


class TestReviewFixes(On):
    """The fix round after the independent review of the hints (scratchpad review/s3_verdicts.json)."""

    PILES = {
        "piles": True,
        "standard": True,
        "cards": [{"card": "Twin Flames", "n": 3, "left": 2}, {"card": "Dilemma of Fate", "n": 2, "left": 2}],
    }

    def low_core(self, queue, v):
        self.only("low_health")
        return self.core(queue, v, query_reply={"deck": self.PILES})

    def test_a_fact_that_goes_false_and_comes_back_fires_again(self):
        v = view()
        v["units"][0].update(carrier=True, hp=4, max_hp=9)
        c = self.low_core([menu(i) for i in range(1, 5)], v)
        self.assertEqual(len(hint_lines(c.wait_for_turn(1))), 1)
        c.adapter.queue.pop(0)
        healed = copy.deepcopy(v)
        healed["units"][0]["hp"] = 9
        healed["round"] = 3
        c.adapter.view_data = healed
        self.assertEqual(hint_lines(c.wait_for_turn(1)), [], "false now")
        c.adapter.queue.pop(0)
        back = copy.deepcopy(v)
        back["round"] = 4
        c.adapter.view_data = back
        self.assertEqual(len(hint_lines(c.wait_for_turn(1))), 1, "true again: a new fact")
        c.adapter.queue.pop(0)
        c.adapter.view_data = copy.deepcopy(back)
        self.assertEqual(hint_lines(c.wait_for_turn(1)), [], "unchanged: nothing")

    def test_a_hint_not_judged_keeps_its_state(self):
        # lone_engager is not judged outside the action phase: a deploy prompt between two action menus does not make
        # the same engagement fire again
        self.only("lone_engager")
        v = view()
        v["units"][0].update(engaged=True, defeat="defeat: enemy +5", exposure={"text": "E1 melee x1, E2 melee x1 = 2"})
        c = self.core([menu(1), menu(2), menu(3)], v)
        self.assertEqual(len(hint_lines(c.wait_for_turn(1))), 1)
        c.adapter.queue.pop(0)
        dep = copy.deepcopy(v)
        dep["phase"], dep["round"] = "deploy", 3
        c.adapter.view_data = dep
        self.assertEqual(hint_lines(c.wait_for_turn(1)), [])
        c.adapter.queue.pop(0)
        again = copy.deepcopy(v)
        again["round"] = 3
        c.adapter.view_data = again
        self.assertEqual(hint_lines(c.wait_for_turn(1)), [], "the same engagement, not judged in between")

    def test_a_re_pair_keeps_the_hints_for_any_seeker_and_the_switch_off(self):
        from session import carry_numbering

        for sk, env in ((NO_ENTRY, "1"), ("griza", "0")):
            with (
                self.subTest(seeker=sk, switch=env),
                mock.patch.dict(os.environ, {"AGENT_BRIDGE_STRATEGY": env}),
            ):
                self.only("one_defeat_to_40")
                v = view(seeker=sk)
                v["opp"]["mastery"] = 36
                v["units"][0]["defeat"] = "defeat: enemy +5"
                old = self.core([menu(1)], v, game_id="g1")
                self.assertEqual(len(hint_lines(old.wait_for_turn(1))), 1)
                old.trigger_failures = {"x": 1}
                new = self.core([menu(2)], copy.deepcopy(v), game_id="g1")
                carry_numbering(old, new)
                self.assertEqual(hint_lines(new.wait_for_turn(1)), [], "not shown again after the re-pair")
                self.assertEqual(new.summary()["hints"], {"one_defeat_to_40": 1})
                self.assertEqual(new.summary()["trigger_failures"], {"x": 1})
                other = self.core([menu(3)], copy.deepcopy(v), game_id="g2")
                carry_numbering(old, other)
                self.assertEqual(len(hint_lines(other.wait_for_turn(1))), 1, "another game: its own")

    def test_a_unit_the_seat_only_controls_is_not_its_own_loss(self):
        # Entrap the Mind: an enemy unit under this seat's control shows mine=true; its defeat words keep the true owner
        self.only("one_defeat_to_40", "lone_engager")
        v = view()
        v["opp"]["mastery"] = 35
        v["units"][0].update(defeat="defeat: enemy +20")
        v["units"].append(
            {"id": "E3", "card": "Raider", "mine": True, "hp": 6, "max_hp": 8, "x": 2, "z": 2, "engaged": True,
             "defeat": "defeat: you +7", "exposure": {"text": "E1 melee x1, E2 melee x1 = 2"}}
        )  # fmt: skip
        got = hint_lines(self.core([menu(1)], v).wait_for_turn(1))
        self.assertTrue(got and all("E3" not in x for x in got), got)
        self.assertIn("one defeat of your M1 (Knight, +20) gives the enemy 55", got[0])
        self.assertEqual(Core._worth({"defeat": "defeat: enemy +10, you -10"}), ("enemy", 10))
        self.assertEqual(Core._worth({"defeat": "defeat: you +7"}), ("you", 7))
        self.assertIsNone(Core._worth({}))

    def test_one_defeat_the_gain_side(self):
        self.only("one_defeat_to_40")
        v = view()
        v["me"]["mastery"] = 36
        v["units"][1].update(defeat="defeat: you +4", carrier=True)
        got = hint_lines(self.core([menu(1)], v).wait_for_turn(1))
        self.assertEqual(
            got,
            [
                "NOTE: you 36/40: one defeat of the enemy's E1 (Raider, +4) gives you 40, 40 or more at the next End "
                "Phase if ahead then; carriers: E1 (+4, carrier: its owner -10)"
            ],
        )
        v["me"]["mastery"] = 35
        self.assertEqual(hint_lines(self.core([menu(1)], v).wait_for_turn(1)), [], "35 + 4 < 40")

    def test_the_damaged_side_chooses_dilemma_of_fate(self):
        dd = C.direct_damage_cards()
        self.assertIn("damage_direct", decks.TAGS["cards"]["Dilemma of Fate"]["tags"])
        self.assertNotIn("Dilemma of Fate", dd)
        v = view()
        v["units"][0].update(carrier=True, hp=4, max_hp=9)
        got = hint_lines(self.low_core([menu(1)], v).wait_for_turn(1))
        self.assertEqual(len(got), 1)
        self.assertNotIn("Dilemma", got[0])

    def test_proxy_attack(self):
        self.only("proxy_attack")
        v = view()
        v["me"]["best_shots"] = {"shots": [SM_SHOT, dict(SM_SHOT, skill=None, through=None, target="E2")]}
        got = hint_lines(self.core([menu(1)], v).wait_for_turn(1))
        self.assertEqual(
            got,
            [
                "NOTE (play): M1 can attack E1 through M2 with Spirit Master (now): 2 attacks with M1's profile, kill "
                "60%, mean 6 dmg, worth 4; M2 makes the attack, so a retaliation answers M2, not M1"
            ],
        )
        v["units"][0]["exhausted"] = True  # the master has activated
        self.assertEqual(hint_lines(self.core([menu(1)], v).wait_for_turn(1)), [])
        v["units"][0]["exhausted"] = False
        v["me"]["best_shots"] = {"shots": [dict(SM_SHOT, skill=None, through=None)]}
        self.assertEqual(hint_lines(self.core([menu(1)], v).wait_for_turn(1)), [], "a plain attack is no proxy line")
        v["me"]["best_shots"] = {"shots": []}
        v["me"]["gains"] = [dict(SM_SHOT, via="move", n=1)]
        got = hint_lines(self.core([menu(1)], v).wait_for_turn(1))
        self.assertIn("(after a move): 1 attack with", got[0])
        d = prompt(1, "swift_reaction", [{"code": "1", "label": "pass"}])
        self.assertEqual(hint_lines(self.core([d], v).wait_for_turn(1)), [], "not at another prompt")

    def burst_view(self):
        v = view()
        v["me"]["echo"] = 5
        v["me"]["legacy"] = {"card": "Ihreniv", "skills": [{"name": "Last Wail"}, {"name": "Essence Burst"}]}
        v["me"]["hand"] = [{"card": "Somber Surrender", "type": "swift", "cost": 3}]
        v["units"][0].update(hp=4, max_hp=10, engaged=True, x=0, z=0, traits=["basic", "Spirit"])
        v["units"][1].update(hp=3, max_hp=8, engaged=True, x=1.2, z=0, defeat="defeat: you +4", traits=["basic"])
        v["units"].append({"id": "M2", "card": "Custodian", "mine": True, "hp": 10, "max_hp": 10, "x": 6, "z": 6})
        return v

    def test_heal_burst(self):
        self.only("heal_burst")
        got = hint_lines(self.core([menu(1)], self.burst_view()).wait_for_turn(1))
        self.assertEqual(
            got,
            [
                "NOTE (play): Somber Surrender (3) heals M1 (hp 4/10), engaged with E1 (engaged by distance: the view "
                "names no pairs): Essence Burst then deals 3 to one of them, which defeats E1 (hp 3, +4) (before its "
                "reductions); it takes the damage from another ally first: 1 from M2 (10 -> 9)"
            ],
        )
        v = self.burst_view()
        v["units"][1]["engaged_with"] = ["M1"]
        v["units"][0]["engaged_with"] = ["E1"]
        got = hint_lines(self.core([menu(1)], v).wait_for_turn(1))
        self.assertNotIn("by distance", got[0], "the Lua pairs when sent")
        for change in (
            lambda v: v["units"][1].update(hp=4),  # the burst (3) does not defeat it
            lambda v: v["units"][0].update(hp=10),  # not wounded: a heal of 0 triggers nothing
            lambda v: v["me"].update(echo=2),  # not payable
            lambda v: v["me"].update(legacy={"card": "X", "skills": []}),  # no Essence Burst
            lambda v: v["units"].pop(2),  # no other ally to take the damage
            lambda v: v["me"].update(hand=[{"card": "Dilemma of Fate", "type": "channel", "cost": 3}]),  # their choice
        ):
            v = self.burst_view()
            change(v)
            c = self.core([menu(1)], v)
            self.assertEqual(hint_lines(c.wait_for_turn(1)), [])
            self.assertEqual(c.summary()["trigger_failures"], {})

    def test_heal_burst_paid_with_health_in_the_seekers_activation(self):
        self.only("heal_burst")
        v = self.burst_view()
        v["me"]["echo"] = 0
        v["units"][2].update(seeker=True, active=True, skills="Soul Sacrifice, Spirit Master")
        self.assertEqual(len(hint_lines(self.core([menu(1, unit="M2")], v).wait_for_turn(1))), 1)
        v["units"][2]["active"] = False
        self.assertEqual(hint_lines(self.core([menu(1)], v).wait_for_turn(1)), [])

    def pact_view(self):
        v = self.burst_view()
        v["me"]["hand"] = [{"card": "Pact of Demise", "type": "channel", "cost": 2}]
        v["units"][0].update(hp=8, defeat="defeat: enemy +3")
        v["units"][1].update(hp=8, carrier=True, defeat="defeat: you +3")
        v["race"] = {"me": {"carriers": [{"target": "E1", "text": "E1 carrier: if it falls, a husk at (1.2,0): ..."}]},
                     "opp": {"carriers": []}}  # fmt: skip
        v["me"]["best_shots"] = {"shots": [dict(SM_SHOT, unit="M1", skill=None, through=None, target="E1", kill=40)]}
        return v

    def test_pact_line(self):
        self.only("pact_line")
        got = hint_lines(self.core([menu(1)], self.pact_view()).wait_for_turn(1))
        self.assertEqual(
            got,
            [
                "NOTE (play): Pact of Demise (2) on M1 and E1 (engaged by distance): both defeated; you +3, the enemy +3; "
                "E1 carries a relic: the enemy -8 (10, never below 0), a husk at (1.2,0) where it stood; net +8 for you; M1 acts once "
                "first (Last Wail, up to 2 AP)"  # S273 fix round (view_verify A3): never the Pact's own enemy
            ],
        )
        v = self.pact_view()
        v["units"][1]["carrier"] = False
        got = hint_lines(self.core([menu(1)], v).wait_for_turn(1))
        self.assertIn("net +0 for you; M1 acts once first", got[0], "a Spirit with Last Wail alone is enough")
        for change in (
            lambda v: (v["units"][1].update(carrier=False), v["units"][0].update(traits=["basic"])),  # no reason
            lambda v: v["units"][1].update(traits=["elite"]),  # a higher rank than the ally
            lambda v: v["me"].update(echo=1),  # not payable
            lambda v: v["units"][0].update(seeker=True),  # a Seeker is never the Pact's ally
        ):
            v = self.pact_view()
            change(v)
            self.assertEqual(hint_lines(self.core([menu(1)], v).wait_for_turn(1)), [])
        d = prompt(1, "proactive_swift_window", [{"code": "1", "label": "pass"}])
        self.assertEqual(hint_lines(self.core([d], self.pact_view()).wait_for_turn(1)), [], "a channel: own menu only")

    def test_the_pact_line_names_the_spot_only(self):
        self.only("husk_lands")
        v = view()
        v["race"] = {
            "me": {
                "carriers": [
                    {
                        "target": "E2",
                        "text": "E2 carrier: its defeat gives you +6; if it falls, a husk at (3,4): your claim DENIED by "
                        'E3; their reclaim: E3 (+10 back unless a unit of yours is within 1" then: M3)',
                    }
                ]
            },
            "opp": {"carriers": []},
        }
        d = prompt(1, "action_select_spell_target", [{"code": "1", "label": "E2"}])
        d["prompt"] = "Pact of Demise -- which pair?"
        got = hint_lines(self.core([d], v).wait_for_turn(1))
        self.assertEqual(
            got,
            [
                "NOTE: the enemy's E2 carries a relic: if it falls, a husk at (3,4) (who can claim it then: the "
                "target rows)"
            ],
        )
        # the carrier's own menu: the entry's whole spot words, with the enemies that can attack it
        v["race"] = {"me": {"carriers": []}, "opp": {"carriers": [dict(v["race"]["me"]["carriers"][0], target="M1",
                     by=["E1", "E2"])]}}  # fmt: skip
        got = hint_lines(self.core([menu(1)], v).wait_for_turn(1))
        self.assertTrue(got[0].startswith("NOTE: M1 carries a relic and E1, E2 can attack it this round"), got)
        v["race"]["opp"]["carriers"][0]["by"] = []
        self.assertEqual(hint_lines(self.core([menu(1)], v).wait_for_turn(1)), [])

    def test_self_damage_reads_the_prompt_shape(self):
        self.only("self_damage_reach")
        opts = [{"code": str(i), "kind": "amount", "label": f"amount {i}"} for i in range(1, 11)]
        d = prompt(1, "action_select_spell_slot_number", opts)
        d["prompt"] = "Somber Surrender — how much damage?"
        d["about_text"] = "Deal any amount of damage to an ally you own, up to its health. Another ally recovers ..."
        v = view()
        v["units"][0]["hp"] = 10
        got = hint_lines(self.core([d], v, query_reply={"deck": self.PILES}).wait_for_turn(1))
        self.assertEqual(
            got,
            [
                "NOTE: the unit you damage M1 is at 10: amounts of 8 or more leave it at 2 or less; the smallest enemy "
                "damage without an attack roll counted is 2 (Twin Flames; 2 such cards or units counted)"
            ],
        )
        tithe = copy.deepcopy(d)
        tithe["about_text"] = "Deal up to 3 damage to an ally to gain that much echo."
        tithe["options"] = opts[:3]
        self.assertEqual(hint_lines(self.core([tithe], v, query_reply={"deck": self.PILES}).wait_for_turn(1)), [])

    def test_lone_engager_boundaries_and_gates(self):
        self.only("lone_engager")
        v = view()
        v["units"][0].update(engaged=True, defeat="defeat: enemy +5", exposure={"text": "E1 melee x1 = 1 attack"})
        self.assertEqual(hint_lines(self.core([menu(1)], v).wait_for_turn(1)), [], "one attacker")
        v["units"][0]["exposure"] = {"text": "E1 melee x1, E2 ranged x2 (after a move) = 3 attacks"}
        got = hint_lines(self.core([menu(1)], v).wait_for_turn(1))
        self.assertEqual(
            got,
            [
                "NOTE: M1 (Knight, hp 10) is engaged and 2 enemy units can attack it (E1, E2); its defeat gives the "
                "enemy +5 (5 -> 10); your units not yet activated besides it: none"
            ],
        )
        v["units"][0]["seeker"] = True
        self.assertEqual(hint_lines(self.core([menu(1)], v).wait_for_turn(1)), [], "the Seeker is low_health's")
        v["units"][0]["seeker"] = False
        v["phase"] = "deploy"
        self.assertEqual(
            hint_lines(self.core([menu(1)], v).wait_for_turn(1)), [], "not judged outside the action phase"
        )

    def test_setup_gates(self):
        v = view(phase="setup")
        v["units"][0].update(carrier=True, hp=4, max_hp=9)
        v["husks"] = [{"id": "husk_1", "used": True}]
        v["clock"] = {"first_short": "both", "both_short_round": 13}
        v["opp"]["mastery"] = 39
        v["units"][0]["defeat"] = "defeat: enemy +5"
        self.only("low_health", "one_defeat_to_40", "lone_engager", "last_round_claims")
        c = self.core([menu(1)], v, query_reply={"deck": self.PILES})
        self.assertEqual(hint_lines(c.wait_for_turn(1)), [])
        self.assertEqual(c.adapter.queries, [], "no query in setup")


class TestHintEngineProperties(On):
    def hint_core(self, queue, v):
        return self.core(queue, v, query_reply={"deck": TestLowHealth.PILES})

    def two_lone(self):
        v = TestHintEngine.busy_view(self)
        v["units"][0].update(hp=9)  # not low yet
        v["units"].append(
            {"id": "M3", "card": "Knight", "mine": True, "hp": 10, "max_hp": 10, "x": 5, "z": 5, "engaged": True,
             "defeat": "defeat: enemy +5", "exposure": {"text": "E1 melee x1, E2 melee x1 = 2"}}
        )  # fmt: skip
        return v

    def test_a_higher_priority_fact_goes_before_an_earlier_pending_one(self):
        self.only("low_health", "one_defeat_to_40", "lone_engager")
        v = self.two_lone()
        c = self.hint_core([menu(1), menu(2)], v)
        first = hint_lines(c.wait_for_turn(1))
        self.assertEqual(len(first), 2)
        self.assertIn("one defeat of", first[0], "95 first")
        self.assertIn("is engaged and 2 enemy units", first[1], "then one lone_engager (60); the other waits")
        c.adapter.queue.pop(0)
        v2 = copy.deepcopy(v)
        v2["units"][0].update(hp=4)
        c.adapter.view_data = v2
        second = hint_lines(c.wait_for_turn(1))
        self.assertEqual(len(second), 1, "the round's third risk")
        self.assertTrue(second[0].startswith("LOW HEALTH: "), "100 before the pending lone_engager (60)")

    def test_a_pending_fact_that_is_no_longer_true_is_not_shown(self):
        self.only("one_defeat_to_40", "lone_engager")
        v = self.two_lone()
        c = self.hint_core([menu(1), menu(2)], v)
        first = hint_lines(c.wait_for_turn(1))
        self.assertEqual(len(first), 2)
        waiting = "M3" if "M2 (" in first[1] else "M2"
        c.adapter.queue.pop(0)
        v2 = copy.deepcopy(v)
        next(u for u in v2["units"] if u["id"] == waiting)["engaged"] = False  # the waiting unit got out
        c.adapter.view_data = v2
        self.assertEqual(hint_lines(c.wait_for_turn(1)), [])
        self.assertEqual(c.summary()["hints_total"], 2)

    def test_the_game_cap(self):
        self.only("low_health")
        c = self.hint_core([menu(i) for i in range(1, 80)], view())
        with mock.patch.object(C, "HINTS_PER_GAME", {"risk": 3, "play": 8}):
            shown = 0
            for r in range(2, 40):
                v = view(rnd=r)
                v["units"][0].update(carrier=True, hp=4 if r % 2 else 9, max_hp=9)
                c.adapter.view_data = v
                shown += len(hint_lines(c.wait_for_turn(1)))
                c.adapter.queue.pop(0)
        self.assertEqual(shown, 3)
        self.assertEqual(c.summary()["hints_total"], 3)
        self.assertEqual(c.summary()["hints"], {"low_health": 3})
        self.assertEqual(c.summary()["hints_by_kind"], {"risk": 3, "play": 0})

    def test_one_of_each_kind_when_both_wait(self):
        # three risks and one play: the reply shows the top risk and the play, not two risks
        self.only("low_health", "one_defeat_to_40", "proxy_attack")
        v = view()
        v["units"][0].update(carrier=True, hp=4, max_hp=9, defeat="defeat: enemy +6, you -10")
        v["units"][1].update(defeat="defeat: you +4")
        v["me"]["mastery"], v["opp"]["mastery"] = 36, 36
        v["me"]["best_shots"] = {"shots": [SM_SHOT]}
        got = hint_lines(self.hint_core([menu(1)], v).wait_for_turn(1))
        self.assertEqual(len(got), 2)
        self.assertTrue(got[0].startswith("LOW HEALTH: "))
        self.assertTrue(got[1].startswith("NOTE (play): "))


class TestAuditAndRecord(On):
    """scripts/agent_bridge/audit_hints.py on a console record (req/ and out/) and on a TTS views.jsonl; the session
    record keeps the hints each reply showed."""

    def record(self, tmp: Path):
        v = view()
        v["opp"]["mastery"] = 36
        v["units"][0].update(defeat="defeat: enemy +5", carrier=True, hp=4, max_hp=9)
        d = menu(1)
        (tmp / "req").mkdir()
        (tmp / "out").mkdir()
        rows = [
            ({"op": "decision"}, d),
            ({"op": "view", "active": "M1"}, {"view": v}),
            ({"op": "answer", "id": 1, "code": "4"}, {"delivered": "end", "next": {"status": "waiting"}}),
        ]
        for i, (r, a) in enumerate(rows, 1):
            (tmp / "req" / f"{i}.json").write_text(json.dumps(r), encoding="utf-8")
            (tmp / "out" / f"{i}.txt").write_text(json.dumps(a), encoding="utf-8")
        (tmp / "decisions.jsonl").write_text(json.dumps({"me": "player1", "p1": "griza:hard", "p2": "polinore:hard"}))
        return d, v

    def test_the_audit_reads_a_console_record(self):
        import tempfile

        import audit_hints as A

        with tempfile.TemporaryDirectory() as t:
            self.record(Path(t))
            g = A.audit_game(Path(t))
        self.assertEqual(g["views"], 1)
        self.assertTrue(g["piles_assumed"])
        self.assertEqual(g["hints"]["one_defeat_to_40"]["fires"], 1)
        # the record has no `deck enemy`: the enemy's printed list stands in (every copy still to come)
        self.assertEqual(g["hints"]["low_health"]["fires"], 1)
        self.assertEqual(set(g["hints"]), set(C.HINTS))

    def test_the_audit_reads_a_views_record_and_core_writes_it(self):
        import tempfile

        import audit_hints as A

        with tempfile.TemporaryDirectory() as t:
            v = view()
            v["opp"]["mastery"] = 36
            v["units"][0]["defeat"] = "defeat: enemy +5"
            c = self.core([menu(1)], v)
            c.view_record = str(Path(t) / "views.jsonl")
            c.wait_for_turn(1)
            g = A.audit_game(Path(t))
        self.assertEqual(g["views"], 1)
        self.assertEqual(g["hints"]["one_defeat_to_40"]["fires"], 1)

    def test_the_session_record_keeps_the_hints_shown(self):
        import tempfile

        from session import Session

        self.only("one_defeat_to_40")
        v = view()
        v["opp"]["mastery"] = 36
        v["units"][0]["defeat"] = "defeat: enemy +5"
        c = self.core([menu(1)], v)
        c.wait_for_turn(1)
        with tempfile.TemporaryDirectory() as t:
            s = Session.__new__(Session)
            s.cfg, s.seat, s.core = {"workdir": t}, None, c
            s._trail("wait_for_turn", {}, "x")
            s._trail("wait_for_turn", {}, "y")
            rows = [json.loads(x) for x in (Path(t) / "agent_trail.jsonl").read_text(encoding="utf-8").splitlines()]
        self.assertEqual(rows[0]["hints"], ["one_defeat_to_40"])
        self.assertNotIn("hints", rows[1], "said once")


class TestSecondFixRound(On):
    """The second verifier's uncovered mutations, the plays' ownership, the Lua's me.spirit_master and engaged_with."""

    burst_view = TestReviewFixes.burst_view
    pact_view = TestReviewFixes.pact_view

    def carrier_menu_view(self):
        # two low units (two LOW HEALTH facts, 100) and an own carrier's menu with a move (husk_lands, 90)
        v = view()
        v["units"][0].update(carrier=True, hp=4, max_hp=9)
        v["units"].append({"id": "M2", "card": "Knight", "mine": True, "hp": 4, "max_hp": 12, "x": 3, "z": 3,
                           "seeker": True})  # fmt: skip
        v["race"] = {"me": {"carriers": []}, "opp": {"carriers": [
            {"target": "M1", "by": ["E1"], "text": "M1 carrier: if it falls, a husk at (1,1): enemy claim NOT denied"}]}}  # fmt: skip
        return v

    def three_risks(self, queue):
        self.only("low_health", "husk_lands")
        return self.core(queue, self.carrier_menu_view(), query_reply={"deck": TestLowHealth.PILES})

    def test_a_pending_fact_waits_through_a_prompt_its_hint_does_not_judge(self):
        swift = prompt(2, "swift_reaction", [{"code": "1", "label": "pass"}])
        c = self.three_risks([menu(1), swift])
        first = hint_lines(c.wait_for_turn(1))
        self.assertTrue(all(x.startswith("LOW HEALTH: ") for x in first) and len(first) == 2)
        c.adapter.queue.pop(0)
        second = hint_lines(c.wait_for_turn(1))
        self.assertEqual(len(second), 1)
        self.assertIn("M1 carries a relic", second[0], "husk_lands, not judged at a reaction prompt, still waits")

    def test_a_re_pair_carries_the_pending_facts_and_the_kind_counts(self):
        from session import carry_numbering

        old = self.three_risks([menu(1)])
        old.adapter.game_id = "g1"
        self.assertEqual(len(hint_lines(old.wait_for_turn(1))), 2)
        new = self.core([prompt(2, "swift_reaction", [{"code": "1", "label": "pass"}])], self.carrier_menu_view(),
                        game_id="g1", query_reply={"deck": TestLowHealth.PILES})  # fmt: skip
        carry_numbering(old, new)
        got = hint_lines(new.wait_for_turn(1))
        self.assertEqual(len(got), 1, "the pending husk_lands fact goes with the game")
        self.assertIn("M1 carries a relic", got[0])
        self.assertEqual(new.summary()["hints_by_kind"], {"risk": 3, "play": 0})

    def test_the_per_kind_game_cap_survives_a_re_pair(self):
        from session import carry_numbering

        self.only("one_defeat_to_40", "lone_engager")
        v = TestHintEngine.busy_view(self)
        with mock.patch.object(C, "HINTS_PER_GAME", {"risk": 1, "play": 8}):
            old = self.core([menu(1)], v, game_id="g1")
            self.assertEqual(len(hint_lines(old.wait_for_turn(1))), 1)
            new = self.core([menu(2)], copy.deepcopy(v), game_id="g1")
            carry_numbering(old, new)
            self.assertEqual(hint_lines(new.wait_for_turn(1)), [], "the game's one risk is spent")

    def test_gains_absorbers_in_the_reply(self):
        self.only()
        v = view()
        v["me"]["gains"] = [{"unit": "M1", "target": "E1", "kind": "melee", "n": 1, "via": "now", "kill": 20,
                             "kill_unabsorbed": 45, "absorbers": ["E4"], "mean": 3, "worth": 4}]  # fmt: skip
        t = self.core([menu(1)], v).wait_for_turn(1)
        line = next(x for x in t.split("\n") if x.startswith("GAINS"))
        self.assertIn("kill 20% while E4 absorbs (45% if not)", line)

    def sm_view(self, **row):
        v = view()
        v["units"][0].update(seeker=True, skills="Soul Sacrifice, Spirit Master", spd=6)
        v["units"].append({"id": "M2", "card": "Tragedy", "mine": True, "hp": 8, "max_hp": 8, "x": 12, "z": 1,
                           "engaged": True, "engaged_with": ["E1"], "traits": ["basic", "Spirit"]})  # fmt: skip
        f = {"spirit": "M2", "master": "M1", "rim": 8.2, "loe": True, "within": False, "one_move": True}
        f.update(row)
        v["me"]["spirit_master"] = [f]
        return v

    def test_proxy_attack_one_move_away_reads_me_spirit_master(self):
        self.only("proxy_attack")
        got = hint_lines(self.core([menu(1)], self.sm_view()).wait_for_turn(1))
        self.assertEqual(
            got,
            [
                "NOTE (play): one move of M1 brings M2 (Tragedy, engaged with E1) within Spirit Master's 6\" with "
                "line of effect (8.2\" rim to rim now), with 1 AP left: one attack through M2 with M1's profile; M2 "
                "makes the attack, so a retaliation answers M2, not M1"
            ],
        )
        for row in ({"within": True}, {"one_move": False}):
            self.assertEqual(hint_lines(self.core([menu(1)], self.sm_view(**row)).wait_for_turn(1)), [], row)
        v = self.sm_view()
        v["units"][0]["exhausted"] = True
        self.assertEqual(hint_lines(self.core([menu(1)], v).wait_for_turn(1)), [], "the master has activated")
        v = self.sm_view()
        v["units"][-1]["engaged"] = False
        self.assertEqual(hint_lines(self.core([menu(1)], v).wait_for_turn(1)), [], "the Spirit has no enemy in melee")

    def test_proxy_attack_on_the_real_spirit_master_rows(self):
        # the real captured view carries me.spirit_master (within: BEST SHOTS lists the attack; no one-move line)
        r = REAL["spirit"]
        rows = r["view"]["me"].get("spirit_master")
        self.assertTrue(rows and all("within" in x and "one_move" in x for x in rows))
        c = real_core(r, "proxy_attack")
        got = [x for x in c._t.split("\n") if x.startswith(PREFIXES)]
        self.assertTrue(got and all(" through " in x for x in got))
        self.assertFalse(any("one move of" in x for x in got))

    def test_plays_count_only_units_the_seat_owns(self):
        # Entrap the Mind: an enemy unit this seat controls shows mine=true but its defeat words keep its owner
        self.only("pact_line", "heal_burst")
        v = self.pact_view()
        v["units"][0]["defeat"] = "defeat: you +3"  # M1 is the enemy's, under this seat's control
        self.assertEqual(hint_lines(self.core([menu(1)], v).wait_for_turn(1)), [])
        v = self.pact_view()
        v["units"][1]["defeat"] = "defeat: enemy +3"  # E1 is this seat's own, under the enemy's control
        self.assertEqual(hint_lines(self.core([menu(1)], v).wait_for_turn(1)), [])
        v = self.burst_view()
        v["units"][0]["defeat"] = "defeat: you +3"
        self.assertEqual(hint_lines(self.core([menu(1)], v).wait_for_turn(1)), [], "heal_burst: not an owned ally")

    def test_pact_and_burst_read_engaged_with(self):
        self.only("pact_line")
        v = self.pact_view()
        v["units"][0]["engaged_with"] = ["E1"]
        v["units"][1]["engaged_with"] = ["M1"]
        got = hint_lines(self.core([menu(1)], v).wait_for_turn(1))
        self.assertIn("on M1 and E1 (engaged): both defeated", got[0])
        v["units"][1].update(x=30, z=30)  # far apart on the rows: the Lua pairs decide, not the distance
        self.assertEqual(len(hint_lines(self.core([menu(1)], v).wait_for_turn(1))), 1)
        v["units"][0]["engaged_with"] = []
        self.assertEqual(hint_lines(self.core([menu(1)], v).wait_for_turn(1)), [], "not engaged with it")

    def test_play_lines_are_facts_not_orders(self):
        lines = []
        for r in REAL.values():
            for hint in ("proxy_attack", "pact_line", "heal_burst"):
                lines += r["expect"][hint]
        for v, h in ((self.pact_view(), "pact_line"), (self.burst_view(), "heal_burst"),
                     (self.sm_view(), "proxy_attack")):  # fmt: skip
            with mock.patch.dict(os.environ, {"AGENT_BRIDGE_HINTS_OFF": ",".join(n for n in C.HINTS if n != h)}):
                lines += hint_lines(self.core([menu(1)], v).wait_for_turn(1))
        self.assertTrue(lines)
        for ln in lines:
            for w in (" should ", " must ", " use ", "you can win", " best to ", " do it", " cast it"):
                self.assertNotIn(w, ln.lower(), ln)

    def test_plays_for_the_second_seat_on_real_views(self):
        keys = [k for k in REAL if k.endswith("_p2")]
        self.assertTrue(keys)
        # the second seat's real Pact of Demise view: the Lua engaged_with pairs, no distance fallback
        r = REAL["pact_line_p2"]
        self.assertTrue(any("engaged_with" in u for u in r["view"]["units"]))
        got = r["expect"]["pact_line"]
        self.assertTrue(got and all("by distance" not in x for x in got))
        for k in keys:
            for hint in ("proxy_attack", "pact_line", "heal_burst"):
                for ln in REAL[k]["expect"][hint]:
                    # codes relative to the viewer: the attacker / the ally is the seat's own (M), the target an E
                    self.assertRegex(ln, r"\bM\d+\b")


class TestGoldens(unittest.TestCase):
    """The recorded replies (tests/fixtures/recorded_golden.json.xz) rendered for a GRIZA seat: with the switch off
    the goldens (they hold the general hints); with it on, the same replies less the card and the hint lines."""

    @classmethod
    def setUpClass(cls):
        cls.data, cls.gold = rf.load(), rf.load_golden()

    def run_seq(self, seq, strategy):
        core = rf.new_core(seq["seat"], seq.get("two_seat", True), strategy=strategy)
        out = []
        for st in seq["steps"]:
            v = copy.deepcopy(st["view"])
            if isinstance(v.get("me"), dict):
                v["me"]["seeker_key"] = "griza"
            core.adapter.put(st["decision"], v)
            out.append(core.wait_for_turn(1.0))
        # the orientation block (core.ORIENTATION_HINT_ROWS) reads the seat's own deck: a recorded seat replayed as
        # Griza against a ranged deck gets `melee_vs_ranged` its own Seeker did not (twice at most: rounds 1 and 2)
        self.assertLessEqual(sum(t.count(C.MELEE_VS_RANGED) for t in out), 2)
        # (2026-12-24) the Seeker's sheet: once, in the seat's first decision reply; the goldens predate it
        first = next(i for i, t in enumerate(out) if "DECISION #" in t)
        self.assertEqual([i for i, t in enumerate(out) if C.SHEET_HEAD in t], [first])
        return [drop_sheet(t, "griza").replace("\n" + C.MELEE_VS_RANGED, "") for t in out]

    def test_off_is_the_golden_text(self):
        with mock.patch.dict(os.environ, {"AGENT_BRIDGE_STRATEGY": "0"}):
            for seq in self.data["sequences"]:
                key = f"seq:{seq['game']}-{seq['seat']}"
                self.assertEqual(self.run_seq(seq, strategy=C.strategy_on()), self.gold[key], key)

    def test_on_adds_only_strategy_lines(self):
        cards = 0
        for seq in self.data["sequences"]:
            key = f"seq:{seq['game']}-{seq['seat']}"
            got = self.run_seq(seq, strategy=True)
            self.assertEqual([strip_notes(t) for t in got], [strip_notes(t) for t in self.gold[key]], key)
            rounds = {st["view"].get("round") for st in seq["steps"] if isinstance(st.get("view"), dict)}
            n = sum(t.count(STRATEGY_CARD) for t in got)
            self.assertLessEqual(n, len(rounds) + (1 if 1 in rounds else 0), key)
            cards += n
        self.assertGreater(cards, 0)


if __name__ == "__main__":
    unittest.main()
