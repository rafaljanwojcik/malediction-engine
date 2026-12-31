"""S414 (owner, 2026-12-30: "the new counter should overwrite existing one, unless deck building agent decides to keep
user edits in (we can point it which cards were added by the user, and let it decide)"): a Deck Workshop request may
carry the player's edits of the built counter (`counter_edits`: the cards the player added and removed, with copies,
against the list they were made on). workshop.py checks and bounds them, the request text the agent reads names them
with one instruction, the HTTP route keeps them, and WORKSHOP_GUIDE.md says what to do. The answer format is unchanged.
The mod's half is spec/s414_workshop_findings_spec.lua (C4-C6).

    python -m unittest discover -s scripts/agent_bridge/tests -p "test_s414_counter_edits.py" -v
"""

from __future__ import annotations

import copy
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import workshop as W  # noqa: E402
from test_http_workshop import paired  # noqa: E402
from test_sd import call  # noqa: E402
from test_workshop import example_body, good_answer  # noqa: E402

GUIDE = (HERE / "WORKSHOP_GUIDE.md").read_text(encoding="utf-8")


def edits(**over) -> dict:
    """The player's edits of Polinore's counter, as the mod sends them (AgentLink._workshop_edits)."""
    e = {
        "seeker": "polinore",
        "from_kind": "built",
        "from_name": "player4-oct-2026",
        "added": {"Echo of Sarstan": 1, "nature's wrath": 2},
        "removed": {"Adrenaline Rush": 1},
    }
    e.update(over)
    return e


def body_with(e, req_id="s414-1") -> dict:
    b = example_body(req_id)
    b["counter_edits"] = e
    return b


class TestParse(unittest.TestCase):
    def test_edits_are_kept_names_resolved_counts_checked(self):
        req = W.parse_request(body_with(edits()))
        e = req.counter_edits
        self.assertEqual("polinore", e["seeker"])
        self.assertEqual("built", e["from_kind"])
        self.assertEqual("player4-oct-2026", e["from_name"])
        # the database spelling, as every other card name of the request
        self.assertEqual({"Echo of Sarstan": 1, "Nature's Wrath": 2}, e["added"])
        self.assertEqual({"Adrenaline Rush": 1}, e["removed"])
        self.assertEqual([], e["unknown"])

    def test_no_edits_is_none(self):
        self.assertIsNone(W.parse_request(example_body()).counter_edits)
        for empty in (None, [], {}):
            self.assertIsNone(W.parse_request(body_with(empty)).counter_edits, empty)
        # an empty Lua table arrives as []: both sides empty is nothing edited
        self.assertIsNone(W.parse_request(body_with(edits(added=[], removed=[]))).counter_edits)
        one = W.parse_request(body_with(edits(added=[]))).counter_edits
        self.assertEqual({}, one["added"])
        self.assertEqual({"Adrenaline Rush": 1}, one["removed"])

    def test_an_unknown_name_is_kept_as_given_and_named(self):
        e = W.parse_request(body_with(edits(added={"Not A Card": 1}))).counter_edits
        self.assertEqual({"Not A Card": 1}, e["added"])
        self.assertEqual(["Not A Card"], e["unknown"])

    def test_a_bad_block_is_refused_with_a_plain_message(self):
        many = {f"Card {i}": 1 for i in range(W.EDIT_NAMES_MAX + 1)}
        for bad, needle in (
            ("x", "counter_edits must be an object"),
            (edits(seeker="nobody"), "unknown Seeker"),
            (edits(from_kind="magic"), "from_kind"),
            (edits(from_name="x" * (W.NAME_MAX + 1)), "from_name"),
            (edits(added={"Echo of Sarstan": 0}), "copies"),
            (edits(added={"Echo of Sarstan": W.COPIES_MAX + 1}), "copies"),
            (edits(added={"x" * (W.NAME_MAX + 1): 1}), "card name"),
            (edits(removed="Adrenaline Rush"), "removed must be"),
            (edits(added=many), f"at most {W.EDIT_NAMES_MAX}"),
        ):
            with self.assertRaises(ValueError) as cm:
                W.parse_request(body_with(bad))
            self.assertIn(needle, str(cm.exception), bad)
        self.assertEqual(30, W.EDIT_NAMES_MAX)
        self.assertEqual(("built", "community", "ranked"), W.EDIT_KINDS)


class TestRequestText(unittest.TestCase):
    def test_the_edits_are_named_with_one_instruction(self):
        text = W.request_text(W.parse_request(body_with(edits())))
        self.assertIn(
            "THE PLAYER EDITED THE COUNTER SHOWN (Polinore (polinore), edited from your earlier counter (built from"
            ' "player4-oct-2026")):',
            text.replace(W.seeker_label("polinore"), "Polinore (polinore)"),
        )
        self.assertIn("  Added by the player: 1 Echo of Sarstan; 2 Nature's Wrath", text)
        self.assertIn("  Removed by the player: 1 Adrenaline Rush", text)
        self.assertIn(
            "keep these edits where they fit your plan, drop them where they weaken it, and say which in `why`", text
        )
        # after the candidates, before the counter rules
        self.assertLess(text.index("CANDIDATE COUNTER DECKS"), text.index("THE PLAYER EDITED"))
        self.assertLess(text.index("THE PLAYER EDITED"), text.index("COUNTER RULES THE PLAYER"))

    def test_a_ready_made_list_and_one_side_empty(self):
        text = W.request_text(
            W.parse_request(body_with(edits(from_kind="ranked", from_name="Top list", removed=[], added={"Bad X": 1})))
        )
        self.assertIn('edited from the top-ranked list "Top list"', text)
        self.assertIn("  Removed by the player: nothing", text)
        self.assertIn("  Not in the card data: Bad X", text)
        text = W.request_text(W.parse_request(body_with(edits(from_kind="community", from_name=""))))
        self.assertIn("edited from the Malediction Stats list):", text)

    def test_no_edits_no_section_and_the_answer_format_unchanged(self):
        plain = W.request_text(W.parse_request(example_body()))
        self.assertNotIn("THE PLAYER EDITED", plain)
        self.assertNotIn("Added by the player", plain)
        with_edits = W.request_text(W.parse_request(body_with(edits())))
        self.assertTrue(plain.endswith(W.ANSWER_FORMAT))
        self.assertTrue(with_edits.endswith(W.ANSWER_FORMAT))
        self.assertEqual({"req", "analysis", "counter"}, W.ANSWER_KEYS)
        self.assertEqual({"based_on", "seeker", "cards", "why", "uses"}, W.COUNTER_KEYS)

    def test_the_same_answer_is_taken_with_or_without_edits(self):
        for body in (example_body("example-1"), body_with(edits(), "example-1")):
            store = W.Store()
            store.new_request(body, 0)
            ok, problems, st = store.submit(copy.deepcopy(good_answer()), 1)
            self.assertTrue(ok, problems)
            self.assertEqual("done", st["state"])


class TestHttpAndGuide(unittest.TestCase):
    def test_the_route_keeps_the_edits_for_the_agent(self):
        ad, tok = paired()
        st, r = call(ad, "/workshop", body_with(edits()), tok)
        self.assertEqual(200, st, r)
        cur = ad.workshop_current()
        self.assertEqual({"Adrenaline Rush": 1}, cur.counter_edits["removed"])
        self.assertIn("THE PLAYER EDITED THE COUNTER SHOWN", W.request_text(cur))
        # a malformed block is a refused body, nothing kept
        st, r = call(ad, "/workshop", body_with(edits(from_kind="magic"), "s414-2"), tok)
        self.assertEqual(400, st)
        self.assertIn("from_kind", r["error"])
        self.assertEqual("s414-1", ad.workshop_current().req_id)

    def test_the_guide_says_what_to_do_with_the_edits(self):
        self.assertIn("THE PLAYER EDITED THE COUNTER SHOWN", GUIDE)
        para = GUIDE[GUIDE.index("**The player edited the counter.**") :].split("\n\n")[0]
        for needle in (
            "added and removed by the player",
            "replaces that edited one",
            "Keep the player's edits where they fit your plan, drop them where",
            "say which in `why`",
            "`uses` line",
        ):
            self.assertIn(needle, para.replace("\n", " "), needle)
        # every card the example names is a real card
        for name in ("Echo of Sarstan", "Tragedy of the Wronged"):
            self.assertIn(name, para)
            self.assertIsNotNone(W.resolve_name(name), name)


if __name__ == "__main__":
    unittest.main()
