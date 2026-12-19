"""The strategy layer (owner-approved 2026-12-19): per-Seeker notes to weigh, never orders.

A round card once at the start of every round (the first decision reply of the round the seat sees), the full notes
in `handbook <seeker>`, and situational lines (last_round_claims, swift_unpayable) at most once a round
each, for the Seekers whose entry lists them (decks.py STRATEGY -> STRATEGY.json). AGENT_BRIDGE_NO_STRATEGY=1
(`serve --no-strategy`) turns all of it off: then every reply is byte-identical to the connector without it (the
recorded goldens, rendered with a Griza seat).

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


def strip_notes(text: str) -> str:
    """A reply less the strategy card and every hint line (the hints share one budget across both groups, so with the
    per-Seeker group on, which general lines show may differ)."""
    return "\n".join(ln for ln in text.split("\n") if not ln.startswith((STRATEGY_CARD, STRATEGY_NOTE, "LOW HEALTH: ")))


class On(unittest.TestCase):
    """Each test runs with the switch on (whatever the environment says), unless it sets it itself."""

    def setUp(self):
        p = mock.patch.dict(os.environ, {"AGENT_BRIDGE_NO_STRATEGY": "0"})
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
            self.assertTrue(set(e["when"]) <= {n for n, h in C.HINTS.items() if h.group == "seeker"}, key)
            self.assertTrue(e["guide"] and all(isinstance(x, str) for x in e["guide"]), key)
        self.assertLess(len((HERE / "STRATEGY.json").read_bytes()), 12000)

    def test_every_guide_line_is_a_bullet_or_a_heading(self):
        # in the rendered handbook: after the title line, every non-blank line is a whole "- " sentence or a heading
        # ending in ":" (a line cut off mid-sentence, or left without its bullet, fails)
        for key in decks.STRATEGY:
            with mock.patch.dict(os.environ, {"AGENT_BRIDGE_NO_STRATEGY": "0"}):
                notes = handbook_text(key).split(STRATEGY_HEAD + "\n", 1)[1]
            lines = notes.rstrip("\n").split("\n")
            self.assertTrue(lines[0])
            for ln in lines[1:]:
                if not ln:
                    continue
                ok = (ln.startswith("- ") and ln.endswith(".")) or (not ln.startswith("-") and ln.endswith(":"))
                self.assertTrue(ok, f"{key}: {ln!r}")

    def test_no_order_wording_and_no_enemy_names(self):
        text = " ".join(GRIZA["guide"]) + " " + GRIZA["card"]
        for s in ("Count the enemy's cancels", "count on the one that helps you less"):
            self.assertNotIn(s, text)
        self.assertIn("play the position in front of you", text)
        own = set(decks.TAGS["decks"]["griza"])
        for seeker, deck in decks.TAGS["decks"].items():
            if seeker != "griza":
                for name in set(deck) - own:
                    self.assertNotIn(name, text, f"an enemy card or Seeker name: {name}")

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
        for s in ("polinore", "sigrith", None, ""):
            self.assertNotIn(STRATEGY_HEAD, handbook_text(s), s)

    def test_switch_off_is_the_old_text(self):
        on = handbook_text("griza")
        with mock.patch.dict(os.environ, {"AGENT_BRIDGE_NO_STRATEGY": "1"}):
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

        with tempfile.TemporaryDirectory() as tmp, mock.patch.dict(os.environ, {}):
            argv = [
                "--token-file", str(Path(tmp) / "tok"), "serve", "--no-game", "--no-strategy", "--hints-off", "long_range"
            ]  # fmt: skip
            said = io.TextIOWrapper(io.BytesIO(), encoding="utf-8")
            with (
                mock.patch.object(cli, "make_httpd", side_effect=RuntimeError("stop")),
                contextlib.redirect_stdout(said),
                self.assertRaises(RuntimeError),
            ):
                cli.main(argv)
            self.assertEqual(os.environ.get("AGENT_BRIDGE_NO_STRATEGY"), "1")
            self.assertFalse(C.strategy_on())
            self.assertEqual(C.hints_off(), {"long_range"})
            self.assertFalse(Core(Fake([])).strategy)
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
        for sk in ("polinore", None):
            self.assertNotIn("STRATEGY", self.core([menu(1)], view(seeker=sk)).wait_for_turn(1), sk)

    def test_never_the_other_seats_seeker(self):
        v = view(seeker="polinore")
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
        with mock.patch.dict(os.environ, {"AGENT_BRIDGE_NO_STRATEGY": "1", "AGENT_BRIDGE_HINTS_OFF": "general"}):
            c = self.core([menu(1), menu(2)], v=self._all_triggers_view())
            self.assertFalse(c.strategy)
            t = c.wait_for_turn(1) + c.state("full")
        self.assertNotIn("STRATEGY", t)
        self.assertNotIn(STRATEGY_NOTE, t)
        self.assertEqual(c.adapter.queries, [], "no enemy-deck query either")
        # and the very reply a seat whose Seeker has no entry reads
        with mock.patch.dict(os.environ, {"AGENT_BRIDGE_NO_STRATEGY": "1", "AGENT_BRIDGE_HINTS_OFF": "general"}):
            v2 = self._all_triggers_view()
            v2["me"]["seeker_key"] = "polinore"
            c2 = self.core([menu(1), menu(2)], v=v2)
            t2 = c2.wait_for_turn(1) + c2.state("full")
        self.assertEqual(t, t2)

    @staticmethod
    def _all_triggers_view():
        v = TestTriggers.base(rnd=12)
        v["units"][0].update(carrier=True, hp=4, max_hp=9)
        return v


class TestTriggers(On):
    def setUp(self):
        super().setUp()
        self.only("last_round_claims", "swift_unpayable")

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
                "last round by the deck clock (the R13 Refresh ends the game; BOTH short at the R13 Refresh: the "
                "player with more mastery then wins, equal mastery is a draw (mastery now: you 20, enemy 25)): "
                "mastery you 20, enemy 25, as things stand you lose; husk claims in reach, +10 each at the end phase, "
                "change that: you husk_1 (M1 now); the enemy none"
            ],
        )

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
                "last round by the deck clock (the R13 Refresh ends the game; you come up short first, 1 Refresh(es) "
                "before the enemy: that Refresh loses, whatever the mastery): mastery you 30, enemy 20, as things "
                "stand you lose; husk claims in reach, +10 each at the end phase, change that: you husk_1 (M1 now); "
                "the enemy none"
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
                "last round by the deck clock (the R13 Refresh ends the game; BOTH short at the R13 Refresh: the "
                "player with more mastery then wins, equal mastery is a draw (mastery now: you 25, enemy 20)): "
                "mastery you 25, enemy 20, as things stand you win; husk claims in reach, +10 each at the end phase, "
                "change that: you husk_2 (M2 after moves); the enemy husk_2 (E3 after moves)"
            ],
        )

    # ---- swift_unpayable
    def test_swift_unpayable_fires_at_the_last_activation(self):
        v = view()
        v["me"]["echo"] = 1
        v["me"]["hand"] = [
            {"card": "Rush of Salvation", "type": "swift", "cost": 3},
            {"card": "Dilemma of Fate", "type": "channel", "cost": 3},
        ]
        self.assertEqual(
            self.notes(v)[0],
            [
                "you hold Rush of Salvation (printed cost 3) with 1 echo and no unit left to activate after this one "
                "this round"
            ],
        )

    def test_swift_unpayable_negations(self):
        v = view()
        v["me"]["hand"] = [{"card": "Rush of Salvation", "type": "swift", "cost": 3}]
        v["me"]["echo"] = 3
        self.assertEqual(self.notes(v)[0], [], "echo enough")
        v["me"]["echo"] = 1
        v["units"].append({"id": "M2", "card": "Knight", "mine": True, "hp": 10, "max_hp": 12, "x": 2, "z": 1})
        self.assertEqual(self.notes(v)[0], [], "not the last unit to activate")
        v["units"][-1]["exhausted"] = True
        self.assertEqual(len(self.notes(v)[0]), 1, "now it is")
        self.assertEqual(self.notes(view(), d=prompt(1, "swift_reaction", [{"code": "1", "label": "pass"}]))[0], [])
        v["units"][-1]["exhausted"] = True
        other = menu(1)
        other["unit_mine"] = False  # the enemy's unit menu shown to this seat: not its own last activation
        self.assertEqual(self.notes(v, d=other)[0], [])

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
        # spirit_master_reach is Griza's (group seeker): a Polinore seat in the same position gets nothing of it
        self.only("spirit_master_reach")
        v = view(seeker="polinore")
        v["units"][0].update(seeker=True, skills="Spirit Master", spd=6)
        v["units"].append(
            {"id": "M2", "card": "Tragedy", "mine": True, "hp": 8, "max_hp": 8, "x": 4, "z": 1, "engaged": True,
             "traits": ["basic", "Spirit"]}
        )  # fmt: skip
        self.assertEqual(self.notes(v)[0], [])
        v["me"]["seeker_key"] = "griza"
        self.assertEqual(len(self.notes(v)[0]), 1)
        # the strategy switch off: the seeker group off
        with mock.patch.dict(os.environ, {"AGENT_BRIDGE_NO_STRATEGY": "1"}):
            self.assertEqual(self.notes(v)[0], [])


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
        for sk, env in (("polinore", "0"), ("griza", "1"), ("sigrith", "1")):
            v = copy.deepcopy(r["view"])
            v["me"]["seeker_key"] = sk
            with mock.patch.dict(os.environ, {"AGENT_BRIDGE_NO_STRATEGY": env}):
                c = self.core([r["decision"]], v, query_reply={"deck": r["deck_enemy"]})
                self.assertEqual(lows(c.wait_for_turn(1)), r["expect"]["low_health"], (sk, env))

    def test_fires_on_a_constructed_view(self):
        v = view()
        v["units"][0].update(carrier=True, hp=4, max_hp=9)
        self.assertEqual(
            self.run1(v)[0],
            [
                "LOW HEALTH: carrier M1 at 4/9; the enemy can still deal damage without an attack roll (2 still to "
                "come: Twin Flames x2; 1 reachable in its discard: Liastrum Discharge)"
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
        self.only("swift_unpayable")
        with mock.patch.object(Core, "_hint_swift_unpayable", side_effect=KeyError("x")):
            t = c.wait_for_turn(1)
        self.assertNotIn(STRATEGY_NOTE, t)
        self.assertEqual(c.summary()["trigger_failures"], {"swift_unpayable": 1})
        # the session record carries it
        import tempfile

        from session import Session

        with tempfile.TemporaryDirectory() as tmp:
            s = Session.__new__(Session)
            s.cfg, s.seat, s.core = {"workdir": tmp}, None, c
            s._trail("wait_for_turn", {}, "x")
            row = json.loads((Path(tmp) / "agent_trail.jsonl").read_text(encoding="utf-8"))
        self.assertEqual(row["trigger_failures"], {"swift_unpayable": 1})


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
            v = view(seeker="polinore")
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
                    got = [ln for ln in c._t.split("\n") if ln.startswith(("NOTE: ", "LOW HEALTH: "))]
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
        self.assertIn("M3 attack E1 (carrier) (melee x1, after a move): hit 55% an attack, mean 2.2 dmg, kill 0% while E4 "
                      "absorbs (0% if not)", bs)  # fmt: skip
        self.assertEqual(bs.count(REAL["bs_absorb"]["view"]["me"]["best_shots"]["legend"]), 1)
        self.assertNotIn("while", bs.split(" | ")[0], "a row with no absorbers: the plain figure")

    def test_gains_row_with_absorbers(self):
        g = dict(REAL["bs_absorb"]["view"]["me"]["best_shots"]["shots"][1])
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

    def test_the_run_time_switch(self):
        with mock.patch.dict(os.environ, {"AGENT_BRIDGE_HINTS_OFF": "general"}):
            c = Core(Fake([]))
            c.my_seeker = "griza"
            self.assertEqual({C.HINTS[n].group for n in c._hints_active()}, {"seeker"})
        with mock.patch.dict(os.environ, {"AGENT_BRIDGE_HINTS_OFF": "low_health, long_range"}):
            act = c._hints_active()
            self.assertNotIn("low_health", act)
            self.assertNotIn("long_range", act)
            self.assertIn("deck_clock", act)
        c.strategy = False
        with mock.patch.dict(os.environ, {"AGENT_BRIDGE_HINTS_OFF": ""}):
            self.assertEqual({C.HINTS[n].group for n in c._hints_active()}, {"general"})


class TestHintEngine(On):
    """The engine: at most two lines a reply, highest priority first; four a round; a fact not shown by the end of
    its round is dropped and fires again only when it becomes true again or worse; edge-triggered."""

    def busy_view(self, rnd=12):
        v = TestTriggers.base(rnd=rnd)
        v["units"][0].update(carrier=True, hp=4, max_hp=9, defeat="defeat: enemy +6, you -10")
        v["units"][1].update(defeat="defeat: you +4")
        v["opp"]["mastery"] = 36
        v["opp"]["discard_reuse"] = (
            "ENEMY DISCARD: 2 cards, banished 0; reuse: R (x) reaches 1 in its discard: Twin Flames"
        )
        v["husks"] = [{"id": "husk_1", "used": True, "by": "enemy"}]
        v["race"]["me"]["claims"] = []
        return v

    def test_two_a_reply_by_priority_four_a_round_then_dropped(self):
        v = self.busy_view()
        c = self.core([menu(i) for i in range(1, 6)], v, query_reply={"deck": TestLowHealth.PILES})

        def hints(t):
            return [ln for ln in t.split("\n") if ln.startswith(("NOTE: ", "LOW HEALTH: "))]

        h1 = hints(c.wait_for_turn(1))
        self.assertEqual(len(h1), 2)
        self.assertTrue(h1[0].startswith("LOW HEALTH: "), "priority 100 first")
        self.assertIn("one defeat of your M1", h1[1], "then one_defeat_to_40 (95)")
        c.adapter.queue.pop(0)
        h2 = hints(c.wait_for_turn(1))
        self.assertEqual(len(h2), 2, "the waiting ones, next")
        c.adapter.queue.pop(0)
        self.assertEqual(hints(c.wait_for_turn(1)), [], "four a round")
        self.assertEqual(sum(c.summary()["hints"].values()), 4)
        # the next round: the dropped facts do not come back while unchanged
        c.adapter.queue.pop(0)
        v2 = copy.deepcopy(v)
        v2["round"] = 13
        v2["clock"] = {
            "first_short": "both",
            "both_short_round": 13,
            "me": {"short_round": 13},
            "opp": {"short_round": 13},
        }
        c.adapter.view_data = v2
        self.assertEqual(hints(c.wait_for_turn(1)), [], "no fact became true or worse")

    def test_edge_triggered_and_again_when_true_again(self):
        self.only("last_husk_claimed")
        v = view()
        v["husks"] = [{"id": "husk_1", "used": True}]
        c = self.core([menu(i) for i in range(1, 6)], v)
        self.assertEqual(len([x for x in c.wait_for_turn(1).split("\n") if x.startswith("NOTE: ")]), 1)
        c.adapter.queue.pop(0)
        self.assertNotIn("NOTE: ", c.wait_for_turn(1))
        self.assertEqual(c.summary()["hints"], {"last_husk_claimed": 1})


class TestGoldens(unittest.TestCase):
    """The recorded replies (tests/fixtures/recorded_golden.json.xz) rendered for a GRIZA seat: with the switch off
    byte-identical to the goldens; with it on, the goldens plus only strategy lines."""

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
        return out

    def test_off_is_the_golden_text(self):
        with mock.patch.dict(os.environ, {"AGENT_BRIDGE_NO_STRATEGY": "1"}):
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
