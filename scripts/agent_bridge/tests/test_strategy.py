"""The strategy layer (owner-approved 2026-12-19): per-Seeker notes to weigh, never orders.

A round card once at the start of every round (the first decision reply of the round the seat sees), the full notes
in `handbook <seeker>`, and situational lines (carrier_low, last_round_claims, swift_unpayable) at most once a round
each, for the Seekers whose entry lists them (decks.py STRATEGY -> STRATEGY.json). AGENT_BRIDGE_NO_STRATEGY=1
(`serve --no-strategy`) turns all of it off: then every reply is byte-identical to the connector without it (the
recorded goldens, rendered with a Griza seat).

python -m unittest scripts.agent_bridge.tests.test_strategy
"""

from __future__ import annotations

import contextlib
import copy
import io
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
    return "\n".join(ln for ln in text.split("\n") if not ln.startswith((STRATEGY_CARD, STRATEGY_NOTE)))


class On(unittest.TestCase):
    """Each test runs with the switch on (whatever the environment says), unless it sets it itself."""

    def setUp(self):
        p = mock.patch.dict(os.environ, {"AGENT_BRIDGE_NO_STRATEGY": "0"})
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
            self.assertTrue(set(e["when"]) <= set(C.STRATEGY_TRIGGERS), key)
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
            argv = ["--token-file", str(Path(tmp) / "tok"), "serve", "--no-game", "--no-strategy"]
            said = io.TextIOWrapper(io.BytesIO(), encoding="utf-8")
            with (
                mock.patch.object(cli, "make_httpd", side_effect=RuntimeError("stop")),
                contextlib.redirect_stdout(said),
                self.assertRaises(RuntimeError),
            ):
                cli.main(argv)
            self.assertEqual(os.environ.get("AGENT_BRIDGE_NO_STRATEGY"), "1")
            self.assertFalse(C.strategy_on())
            self.assertFalse(Core(Fake([])).strategy)
        said.flush()
        self.assertNotIn(b"strateg", said.buffer.getvalue().lower(), "the host's own lines do not say the mode")


class TestRoundCard(On):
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
        with mock.patch.dict(os.environ, {"AGENT_BRIDGE_NO_STRATEGY": "1"}):
            c = self.core([menu(1), menu(2)], v=self._all_triggers_view())
            self.assertFalse(c.strategy)
            t = c.wait_for_turn(1) + c.state("full")
        self.assertNotIn("STRATEGY", t)
        self.assertNotIn(STRATEGY_NOTE, t)
        self.assertEqual(c.adapter.queries, [], "no enemy-deck query either")
        # and the very reply a seat whose Seeker has no entry reads
        with mock.patch.dict(os.environ, {"AGENT_BRIDGE_NO_STRATEGY": "1"}):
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

    # ---- carrier_low
    def test_carrier_low_fires(self):
        v = view()
        v["units"][0].update(carrier=True, hp=4, max_hp=9)
        notes, c = self.notes(v)
        self.assertEqual(
            notes,
            [
                "Carrier M1 is at 4/9; the enemy can still deal damage without an attack roll (2 still to come: "
                "Twin Flames x2; 1 reachable in its discard: Liastrum Discharge)"
            ],
        )
        self.assertEqual(c.adapter.queries, [("deck", {"name": "enemy"})])

    def test_carrier_low_negations(self):
        v = view()
        v["units"][0].update(carrier=True, hp=5, max_hp=9)  # above half
        self.assertEqual(self.notes(v)[0], [])
        v["units"][0].update(carrier=False, hp=4, max_hp=9)  # not a carrier, not the Seeker
        self.assertEqual(self.notes(v)[0], [])
        v["units"][0].update(seeker=True)
        none_left = {"piles": True, "standard": True, "cards": [{"card": "Twin Flames", "n": 3, "left": 0}]}
        self.assertEqual(self.notes(v, piles=none_left)[0], [], "nothing without a roll still to come or in reach")

    def test_carrier_low_seeker_and_an_unknown_list(self):
        v = view()
        v["units"][0].update(seeker=True, hp=7, max_hp=14)
        notes, _ = self.notes(v, piles={"piles": True, "standard": False, "reuse": []})
        self.assertEqual(
            notes,
            [
                "Your Seeker M1 is at 7/14; the enemy may deal damage without an attack roll (its deck list is "
                "unknown, so what is still to come cannot be counted; the count covers the printed standard decks' "
                "cards only)"
            ],
        )
        self.assertNotIn("none", notes[0])
        notes, _ = self.notes(v, piles={"error": "the game is busy"})
        self.assertTrue(notes[0].startswith("Your Seeker M1 is at 7/14; the enemy's piles are not available now"))

    def test_carrier_low_never_says_none_and_names_what_the_count_covers(self):
        v = view()
        v["units"][0].update(carrier=True, hp=4, max_hp=9)
        # a reuse effect reaching a card outside the classification (a custom card): the count covers tagged ones
        piles = copy.deepcopy(self.PILES)
        piles["reuse"][0]["cards"].append({"card": "Some Custom Spell", "n": 1})
        notes, _ = self.notes(v, piles=piles)
        self.assertEqual(
            notes,
            [
                "Carrier M1 is at 4/9; the enemy may deal damage without an attack roll (some of its cards are outside "
                "the classification; the count covers the printed standard decks' cards only; counted: 2 still to "
                "come: Twin Flames x2; 1 reachable in its discard: Liastrum Discharge)"
            ],
        )
        # a custom deck whose reuse reaches a tagged card
        custom = {"piles": True, "standard": False, "reuse": [{"pile": "its", "cards": [{"card": "Twin Flames"}]}]}
        notes, _ = self.notes(v, piles=custom)
        self.assertIn("counted: 1 reachable in its discard: Twin Flames", notes[0])
        self.assertNotIn("none", notes[0])

    def test_carrier_low_counts_enemy_units_on_the_table(self):
        v = view()
        v["units"][0].update(carrier=True, hp=4, max_hp=9)
        v["units"][1]["card"] = "Revalis Penitent"  # tagged damage_direct: Noxious Fumes, no attack roll
        none_left = {"piles": True, "standard": True, "cards": [{"card": "Twin Flames", "n": 3, "left": 0}]}
        self.assertEqual(
            self.notes(v, piles=none_left)[0],
            [
                "Carrier M1 is at 4/9; the enemy can still deal damage without an attack roll (on the table: E1 "
                "(Revalis Penitent))"
            ],
        )

    def test_carrier_low_a_failing_query_is_not_sent_again_this_round(self):
        v = view()
        v["units"][0].update(carrier=True, hp=4, max_hp=9)
        c = self.core([menu(1), menu(2)], v)
        calls = []

        def boom(op, **kw):
            calls.append(op)
            raise RuntimeError("the link broke")

        c.adapter.query = boom
        self.assertEqual(self.notes(v, c=c)[0], [])
        c.adapter.queue.pop(0)
        self.assertEqual(self.notes(v, c=c)[0], [])
        self.assertEqual(calls, ["deck"], "once a round, not on every reply")

    def test_carrier_low_once_a_round(self):
        v = view()
        v["units"][0].update(carrier=True, hp=4, max_hp=9)
        c = self.core([menu(1), menu(2), menu(3)], v, query_reply={"deck": self.PILES})
        self.assertEqual(len(self.notes(v, c=c)[0]), 1)
        c.adapter.queue.pop(0)
        self.assertEqual(self.notes(v, c=c)[0], [])
        c.adapter.queue.pop(0)
        c.adapter.view_data = v = copy.deepcopy(v)
        v["round"] = 3
        self.assertEqual(len(self.notes(v, c=c)[0]), 1)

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
                "you hold Rush of Salvation (printed cost 3) with 1 echo at your last activation this round: at that "
                "cost it cannot be paid in the enemy's activations after it unless your echo rises"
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

    def test_a_seeker_without_the_trigger_gets_no_line(self):
        v = view(seeker="polinore")
        v["units"][0].update(carrier=True, hp=4, max_hp=9)
        v["me"]["echo"] = 1
        v["me"]["hand"] = [{"card": "Rush of Salvation", "type": "swift", "cost": 3}]
        notes, c = self.notes(v)
        self.assertEqual(notes, [])
        self.assertEqual(c.adapter.queries, [])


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
            self.assertEqual([strip_notes(t) for t in got], self.gold[key], key)
            rounds = {st["view"].get("round") for st in seq["steps"] if isinstance(st.get("view"), dict)}
            n = sum(t.count(STRATEGY_CARD) for t in got)
            self.assertLessEqual(n, len(rounds) + (1 if 1 in rounds else 0), key)
            cards += n
        self.assertGreater(cards, 0)


if __name__ == "__main__":
    unittest.main()
