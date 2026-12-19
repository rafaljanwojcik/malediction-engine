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
# the approved Griza card is 469 characters (the brief asked for at most 450; the owner's wording is kept verbatim
# and the overshoot reported): a later card may not grow past this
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
                "Your Seeker M1 is at 7/14; the enemy can still deal damage without an attack roll (its deck list is "
                "unknown, so what is still to come cannot be counted; none reachable in a discard now)"
            ],
        )
        notes, _ = self.notes(v, piles={"error": "the game is busy"})
        self.assertTrue(notes[0].startswith("Your Seeker M1 is at 7/14; the enemy's piles are not available now"))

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
                "last round by the deck clock (the R13 Refresh ends the game): mastery you 20, enemy 25 (you are 5 "
                "behind); husk claims in reach, +10 each at the end phase: you husk_1 (M1 now); the enemy none"
            ],
        )

    def test_last_round_claims_negations(self):
        d = prompt(1, "end_phase_claim", [{"code": "1", "label": "pass"}])
        self.assertEqual(self.notes(self.base(rnd=11), d=d)[0], [], "not the last round")
        v = self.base(rnd=12)
        v["me"]["mastery"] = 0
        self.assertEqual(self.notes(v, d=d)[0], [], "one claim does not change who is ahead (0 to 25)")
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
                "last round by the deck clock (the R13 Refresh ends the game): mastery you 25, enemy 20 (you are 5 "
                "ahead); husk claims in reach, +10 each at the end phase: you husk_2 (M2 after moves); the enemy "
                "husk_2 (E3 after moves)"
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
                "you hold Rush of Salvation (3) with 1 echo at your last activation this round: it cannot be paid in "
                "the enemy's activations after it unless your echo rises"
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
            self.assertLessEqual(n, len(rounds), key)
            cards += n
        self.assertGreater(cards, 0)


if __name__ == "__main__":
    unittest.main()
