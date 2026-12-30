"""The Deck Workshop's connector side (scripts/agent_bridge/workshop.py): the request store, the request text, the
answer check, the legality rules (parity with scripts/gen_deck_lists.py check_list), the guide and the mod's reply.

PYTHONIOENCODING=utf-8 python -m unittest test_workshop   (from scripts/agent_bridge/tests)
"""

from __future__ import annotations

import copy
import json
import re
import sys
import time
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parents[1]
ROOT = HERE.parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(ROOT / "scripts"))
import workshop as W  # noqa: E402
from gen_deck_lists import DeckListError, check_list  # noqa: E402
from gen_deck_lists import load_card_db as gdl_db  # noqa: E402

COMMUNITY = json.loads((HERE / "community_decks.json").read_text(encoding="utf-8"))
RANKED = json.loads((HERE / "ranked_decks.json").read_text(encoding="utf-8"))
BOXES = json.loads((ROOT / "data" / "card_effect_tags.json").read_text(encoding="utf-8"))["decks"]
GUIDE = (HERE / "WORKSHOP_GUIDE.md").read_text(encoding="utf-8")


def box(key: str) -> dict:
    db = W.card_db()
    return {n: c for n, c in BOXES[key].items() if db[n]["card_type"] not in ("seeker", "legacy")}


def shipped() -> list[tuple[str, str, dict]]:
    """[(seeker, label, cards)] for every box, community and ranked list the mod ships."""
    out = [(k, f"box {k}", box(k)) for k in BOXES]
    for kind, src in (("community", COMMUNITY), ("ranked", RANKED)):
        for k, lists in src.items():
            if k.startswith("_"):
                continue
            for name, e in lists.items():
                out.append((k, f"{kind} {k}/{name}", dict(e["cards"])))
    return out


def cand(seeker: str, kind: str, name: str, why=None) -> dict:
    e = (COMMUNITY if kind == "community" else RANKED)[seeker][name]
    return {
        "seeker": seeker,
        "kind": kind,
        "name": name,
        "title": e.get("name", name),
        "source": e["source"],
        "cards": dict(e["cards"]),
        "score": 0.61,
        "why": why or [f"{seeker} list"],
    }


def example_body(req_id: str = "example-1") -> dict:
    """The worked example's request: Thundersteps veloma-oct-2026 against Polinore, Morrida and Londriel lists."""
    return {
        "req_id": req_id,
        "seeker": "thundersteps",
        "cards": dict(COMMUNITY["thundersteps"]["veloma-oct-2026"]["cards"]),
        "analysis": {
            "total": 30,
            "types": {"unit": 16, "channel": 11, "swift": 1, "attachment": 2},
            "curve": [0, 2, 7, 8, 9, 4, 0],
            "ranks": {"basic": 19, "elite": 6, "unique": 5},
            "unit_avg_cost": 3.9,
            "classes": {"extra": {"copies": 10, "cards": ["Adrenaline Rush", "Endless Rage"]}},
            "tags": ["push_pull"],
            "notes": {"well": ["fast units"], "open": ["one swift"]},
        },
        "candidates": [
            cand("polinore", "community", "player4-oct-2026", ["Polinore 60% over 30 games vs Thundersteps"]),
            cand("morrida", "ranked", "countess-fight-pit"),
            cand("londriel", "ranked", "the-deck"),
        ],
    }


def real_requests() -> list[dict]:
    return [
        example_body("r-thundersteps"),
        {
            "req_id": "r-sigrith",
            "seeker": "sigrith",
            "cards": box("sigrith"),
            "analysis": {},
            "candidates": [
                cand("liena", "ranked", "karmacontrol"),
                cand("thundersteps", "ranked", "full-agro-tournament"),
                cand("morrida", "community", "price-of-devotion-article"),
            ],
        },
        {
            "req_id": "r-ingor",
            "seeker": "ingor",
            "cards": dict(RANKED["ingor"]["try-and-deck-me-out"]["cards"]),
            "analysis": {},
            "candidates": [
                cand("thundersteps", "community", "veloma-oct-2026"),
                cand("sigrith", "ranked", "muie"),
                cand("griza", "community", "pat-sept-2026"),
            ],
        },
    ]


def worked_example() -> dict:
    m = re.search(r"<!-- worked example[^>]*-->\s*```json\n(.*?)\n```", GUIDE, re.S)
    assert m, "the guide holds no worked example block"
    return json.loads(m.group(1))


def good_answer() -> dict:
    return worked_example()


def with_uses(a: dict, req=None) -> dict:
    """S409: the answer's counter with a use line for every card it adds to candidate 1's list (an answer that adds
    cards with no use line is refused); the lines of cards it no longer adds go."""
    base = (req.candidates[0]["cards"]) if req is not None else dict(COMMUNITY["polinore"]["player4-oct-2026"]["cards"])
    added = W.added_cards(base, {W.resolve_name(k) or k: n for k, n in a["counter"]["cards"].items()})
    a["counter"]["uses"] = {n: f"Use {n} against this deck when the board allows." for n in added}
    return a


class Base(unittest.TestCase):
    def setUp(self):
        self.store = W.Store()
        self.req = self.store.new_request(example_body(), now=100.0)

    def refused(self, answer, *needles):
        ok, problems, norm = W.validate(answer, self.req)
        self.assertFalse(ok, problems)
        self.assertIsNone(norm)
        joined = " | ".join(problems)
        for n in needles:
            self.assertIn(n, joined)
        return problems


# ------------------------------------------------------------------------------------------------------ the store
class TestStore(Base):
    def test_new_request_and_pending_state(self):
        st = self.store.state("example-1")
        self.assertEqual(st["state"], "pending")
        self.assertEqual(st["created"], 100.0)
        self.assertEqual(st["attempts"], 0)

    def test_newer_request_replaces_older(self):
        self.store.new_request(example_body("example-2"), now=200.0)
        self.assertEqual(self.store.state("example-1")["state"], "unknown")
        self.assertEqual(self.store.state("example-2")["state"], "pending")
        self.assertEqual(self.store.current.req_id, "example-2")

    def test_unknown_request(self):
        self.assertEqual(self.store.state("nope")["state"], "unknown")
        self.assertEqual(W.Store().state("x")["state"], "unknown")

    def test_done_carries_the_reply(self):
        ok, problems, st = self.store.submit(good_answer(), now=150.0)
        self.assertTrue(ok, problems)
        self.assertEqual(st["state"], "done")
        self.assertEqual(st["answered"], 150.0)
        self.assertEqual(st["answer"]["req_id"], "example-1")
        self.assertEqual(st["answer"]["counter"]["seeker"], "polinore")
        ok, problems, st = self.store.submit(good_answer(), now=160.0)
        self.assertFalse(ok)
        self.assertIn("answered already", problems[0])
        self.assertEqual(st["state"], "done")

    def test_three_refusals_cap(self):
        bad = good_answer()
        bad["counter"]["cards"]["Twin Flames"] = 4
        for i in range(1, 3):
            ok, _problems, st = self.store.submit(bad, now=100.0 + i)
            self.assertFalse(ok)
            self.assertEqual(st["state"], "pending")
            self.assertEqual(st["attempts"], i)
            self.assertIn("Twin Flames: 4 copies, a basic card allows 3", " ".join(st["why"]))
        ok, _problems, st = self.store.submit(bad, now=110.0)
        self.assertEqual(st["state"], "refused")
        self.assertEqual(len(st["why"]), 3)
        ok, problems, st = self.store.submit(good_answer(), now=120.0)
        self.assertFalse(ok)
        self.assertIn("refused three times", problems[0])
        self.assertEqual(st["state"], "refused")

    def test_stale_answer_does_not_count(self):
        a = good_answer()
        a["req"] = "older"
        ok, problems, st = self.store.submit(a)
        self.assertFalse(ok)
        self.assertIn("current request is 'example-1'", problems[0])
        self.assertEqual(st["attempts"], 0)

    def test_module_store(self):
        W.new_request(example_body("mod-1"), now=1)
        self.assertEqual(W.current().req_id, "mod-1")
        self.assertEqual(W.state("mod-1")["state"], "pending")
        ok, _p, st = W.submit(dict(good_answer(), req="mod-1"), now=2)
        self.assertTrue(ok, _p)
        self.assertEqual(st["state"], "done")

    def test_submit_without_request(self):
        ok, problems, st = W.Store().submit(good_answer())
        self.assertFalse(ok)
        self.assertEqual(st["state"], "unknown")

    def test_the_same_request_posted_again_keeps_its_answer(self):
        # fix round: the mod re-posts after a stalled callback; an accepted answer must not be wiped
        ok, _p, _st = self.store.submit(good_answer(), now=150.0)
        self.assertTrue(ok, _p)
        req = self.store.current
        again = self.store.new_request(example_body(), now=160.0)
        self.assertIs(req, again)
        st = self.store.state("example-1")
        self.assertEqual("done", st["state"])
        self.assertEqual(150.0, st["answered"])
        # the same id with another body is a new request
        other = example_body()
        other["cards"] = dict(other["cards"])
        first = sorted(other["cards"])[0]
        other["cards"][first] -= 1
        if not other["cards"][first]:
            del other["cards"][first]
        new = self.store.new_request(other, now=170.0)
        self.assertIsNot(req, new)
        self.assertEqual("pending", self.store.state("example-1")["state"])

    def test_cancel_drops_the_request(self):
        self.assertFalse(self.store.cancel("other"))
        self.assertEqual("pending", self.store.state("example-1")["state"])
        self.assertTrue(self.store.cancel("example-1"))
        self.assertIsNone(self.store.current)
        self.assertEqual("unknown", self.store.state("example-1")["state"])
        self.assertFalse(self.store.cancel("example-1"))
        self.assertEqual(W.NO_REQUEST_TEXT, W.request_text(self.store.current))

    def test_a_request_is_keyed_by_its_vm_when_sent(self):
        store = W.Store()
        store.new_request(dict(example_body("w1"), vm="vm-A"), now=1.0)
        self.assertEqual("pending", store.state("w1", "vm-A")["state"])
        self.assertEqual("unknown", store.state("w1", "vm-B")["state"], "a reloaded mod's w1 is another request")
        self.assertEqual("pending", store.state("w1")["state"], "no vm given: the id alone")
        self.assertFalse(store.cancel("w1", "vm-B"))
        self.assertTrue(store.cancel("w1", "vm-A"))
        # a new VM's request of the same id replaces the old one (never kept as "the same")
        store.new_request(dict(example_body("w1"), vm="vm-A"), now=2.0)
        old = store.current
        store.new_request(dict(example_body("w1"), vm="vm-B"), now=3.0)
        self.assertIsNot(old, store.current)
        self.assertEqual("vm-B", store.current.vm)

    def test_a_reply_that_cannot_be_built_leaves_the_request_pending(self):
        # fix round: answer_for_mod raising must not leave "done" without an answer
        real = W.answer_for_mod

        def boom(_norm):
            raise ValueError("the reply is 30000 bytes; at most 24576")

        W.answer_for_mod = boom
        try:
            ok, problems, st = self.store.submit(good_answer(), now=150.0)
        finally:
            W.answer_for_mod = real
        self.assertFalse(ok)
        self.assertIn("30000 bytes", problems[0])
        self.assertEqual("pending", st["state"])
        self.assertIsNone(self.store.current.answer)
        self.assertEqual(1, st["attempts"])
        ok, problems, st = self.store.submit(good_answer(), now=160.0)
        self.assertTrue(ok, problems)
        self.assertEqual("done", st["state"])
        self.assertIsNotNone(st["answer"])


# --------------------------------------------------------------------------------------------- request validation
class TestRequestBody(unittest.TestCase):
    def bad(self, mutate, needle):
        body = example_body()
        mutate(body)
        with self.assertRaises(ValueError) as cm:
            W.parse_request(body)
        self.assertIn(needle, str(cm.exception))

    def test_refusals(self):
        self.bad(lambda b: b.update(seeker="kar-mamok"), "unknown Seeker")
        self.bad(lambda b: b.update(cards=["Tarok Beast"]), "cards must be an object")
        self.bad(lambda b: b.update(cards={}), "cards must be an object")
        self.bad(lambda b: b.update(cards={"Tarok Beast": 51}), "from 1 to 50")
        self.bad(lambda b: b.update(cards={"Tarok Beast": "3"}), "whole number")
        self.bad(lambda b: b.update(cards={f"Card {i}": 1 for i in range(61)}), "at most 60")
        self.bad(lambda b: b.update(cards={"Tarok Beast": 50, "Cabra Mauler": 50, "Spirit Shaman": 1}), "at most 100")
        self.bad(lambda b: b.update(cards={"x" * 81: 1}), "a card name must be")
        self.bad(lambda b: b.update(req_id=""), "req_id")
        self.bad(lambda b: b.update(req_id="a b"), "req_id")
        self.bad(lambda b: b.update(req_id=True), "req_id")
        self.bad(lambda b: b.update(analysis=[1]), "analysis must be an object")
        self.bad(lambda b: b.update(analysis={"x": "y" * 9000}), "analysis is longer")
        self.bad(lambda b: b.update(candidates=b["candidates"] * 2), "at most 3")
        self.bad(lambda b: b["candidates"][0].update(seeker="thundersteps"), "never the player's own Seeker")
        self.bad(lambda b: b["candidates"][0].update(kind="mine"), "kind must be one of")
        self.bad(lambda b: b["candidates"][0].update(cards={}), "candidate 1 cards")
        self.bad(lambda b: b["candidates"][1].update(why=[1]), "candidate 2 why")
        self.bad(lambda b: b["candidates"][0].update(name=""), "candidate 1 name")
        with self.assertRaises(ValueError):
            W.parse_request("not json")
        with self.assertRaises(ValueError):
            W.parse_request([1])

    def test_json_text_and_names(self):
        body = example_body()
        body["req_id"] = 7
        body["cards"] = {"Raptor’s Lift": 2, "tarok beast": 3, "Imported Card": 1}
        req = W.parse_request(json.dumps(body))
        self.assertEqual(req.req_id, "7")
        self.assertEqual(req.cards, {"Imported Card": 1, "Raptor's Lift": 2, "Tarok Beast": 3})
        self.assertEqual(req.unknown, ["Imported Card"])
        self.assertIn("Not in the card data", W.request_text(req))

    def test_optional_parts(self):
        req = W.parse_request({"req_id": "a", "seeker": "griza", "cards": box("griza")})
        self.assertEqual(req.candidates, [])
        self.assertEqual(req.analysis, {})
        self.assertIn("none sent", W.request_text(req))
        req = W.parse_request(
            {"req_id": "b", "seeker": "griza", "cards": box("griza"), "analysis": [], "candidates": []}
        )
        self.assertEqual(req.analysis, {})  # an empty Lua table encodes as []


# ---------------------------------------------------------------------------------------------- the request text
class TestRequestText(unittest.TestCase):
    def test_sizes_and_budget(self):
        sizes = {}
        for body in real_requests():
            req = W.parse_request(body)
            text = W.request_text(req)
            sizes[body["req_id"]] = len(text)
            self.assertLessEqual(len(text), W.TEXT_BUDGET)
            # the player's cards are there with their whole texts
            for name in req.cards:
                self.assertIn(W._card_line(name, req.cards[name], whole=True), text)
            # the top candidate's pool is printed, the others are offered
            self.assertIn(f"CARD POOL of {W.seeker_label(req.candidates[0]['seeker'])}", text)
            self.assertIn("workshop pool <seeker>", text)
            self.assertIn("ANSWER FORMAT", text)
        print(f"\nrequest_text sizes: {sizes}")

    def test_sections(self):
        text = W.request_text(W.parse_request(example_body()))
        for part in (
            "DECK WORKSHOP REQUEST example-1",
            "TASK",
            "THE PLAYER'S DECK: Thundersteps (thundersteps), Legacy Storm's Eye",
            "THE MOD'S OWN ANALYSIS",
            "classes (copies carrying each effect class): extra 10 (Adrenaline Rush, Endless Rage)",
            "note (open): one swift",
            "Candidate 1: Polinore, Prime Archivist (polinore)",
            "Source: Malediction Stats meta report Oct-Nov 2026 (Player4, 3-1)",
            "Why: Polinore 60% over 30 games vs Thundersteps",
            "polinore against thundersteps: 60% over 30 games",
            "COUNTER RULES THE PLAYER'S LIST MEETS",
            "channels_cancel",
            "Legality: legal.",
        ):
            self.assertIn(part, text)

    def test_rules_say_which_side_is_which(self):
        # S400: the rule texts speak to the player ("your" = the player's list, "its" = the counter deck); the request
        # says so before the rules, fills {mine} with the player's count and writes {its} as N
        text = W.request_text(W.parse_request(example_body()))
        head = text.index("COUNTER RULES THE PLAYER'S LIST MEETS")
        self.assertIn('"your" = the PLAYER\'S list, "its" = the CANDIDATE counter deck', text[head : head + 300])
        rules = [ln for ln in text[head:].split("\n") if ln.startswith("- ")]
        self.assertTrue(rules)
        for ln in rules:
            self.assertNotIn("{mine}", ln)
            self.assertNotIn("{its}", ln)
            self.assertTrue(ln.split(": ", 1)[1].startswith("Your "), ln)
        for r in W.counter_rules():
            self.assertTrue(r["text"].startswith("Your "), r["id"])
            self.assertNotIn("{their}", r["text"])
            self.assertNotIn("{yours}", r["text"])

    def test_small_sample_flag(self):
        body = example_body()
        body["seeker"] = "auric"
        body["cards"] = box("auric")
        body["candidates"] = [cand("nartak", "community", "guide-built")]
        text = W.request_text(W.parse_request(body))
        self.assertIn("nartak against auric", text)
        self.assertIn("a small sample", text)

    def test_deterministic(self):
        a = W.request_text(W.parse_request(example_body()))
        b = W.request_text(W.parse_request(copy.deepcopy(example_body())))
        self.assertEqual(a, b)
        shuffled = example_body()
        shuffled["cards"] = dict(reversed(list(shuffled["cards"].items())))
        self.assertEqual(a, W.request_text(W.parse_request(shuffled)))

    def test_budget_drops_pool_then_texts_never_player_texts(self):
        req = W.parse_request(example_body())
        full = W.request_text(req)
        with mock.patch.object(W, "TEXT_BUDGET", len(full) - 1):
            text = W.request_text(req)
        self.assertNotIn("texts cut at", text)
        self.assertIn("CARD POOL of Polinore", text)
        with mock.patch.object(W, "TEXT_BUDGET", 100):
            text = W.request_text(req)
        self.assertIn("left out to keep this text short", text)
        for name in req.cards:
            self.assertIn(W._card_line(name, req.cards[name], whole=True), text)

    def test_pool(self):
        t = W.pool_text("polinore")
        self.assertIn("Twin Flames (2, basic channel)", t)
        self.assertIn("No faction", t)
        self.assertNotIn("Tarok Beast", t)
        self.assertNotIn("Polinore, Prime Archivist (", t.split("\n", 1)[1])
        self.assertIn("unknown Seeker", W.pool_text("nobody"))
        g = W.pool_text("griza")
        self.assertIn("Order of the Shattered Throne", g)
        self.assertIn("Legion of the Fallen", g)

    def test_cards_text(self):
        t = W.cards_text("Twin Flames; Raptor’s Lift; Twin Flame")
        self.assertIn("Twin Flames (channel", t)
        self.assertIn("Raptor's Lift (channel", t)
        self.assertIn("did you mean Twin Flames", t)

    def test_no_request(self):
        self.assertIn("no open Workshop request", W.request_text(None))


# ------------------------------------------------------------------------------------------------------ validate
class TestValidate(Base):
    def test_worked_example_passes(self):
        ok, problems, norm = W.validate(worked_example(), self.req)
        self.assertTrue(ok, problems)
        self.assertEqual(norm["counter"]["based_on"], 1)
        self.assertEqual(norm["counter"]["changed"], 3)
        self.assertEqual(norm["analysis"]["deck"]["Retribution"], 1)
        self.assertNotIn("Choice of Brutality", norm["analysis"]["deck"])

    def test_json_text_answer(self):
        ok, problems, _ = W.validate(json.dumps(good_answer()), self.req)
        self.assertTrue(ok, problems)
        self.refused("{nope", "not JSON")
        self.refused([1], "must be a JSON object")

    def test_req_mismatch(self):
        a = good_answer()
        a["req"] = "other"
        self.refused(a, "current request is 'example-1'")

    def test_parts_optional(self):
        a = good_answer()
        del a["counter"]
        self.assertTrue(W.validate(a, self.req)[0])
        a = good_answer()
        del a["analysis"]
        self.assertTrue(W.validate(a, self.req)[0])
        self.refused({"req": "example-1"}, "neither analysis nor counter")
        self.refused({"req": "example-1", "analysis": {}}, "analysis is empty")

    def test_unknown_fields(self):
        a = good_answer()
        a["deck"] = {}
        self.refused(a, "unknown fields deck")
        a = good_answer()
        a["analysis"]["score"] = 1
        self.refused(a, "analysis has unknown fields score")
        a = good_answer()
        a["counter"]["name"] = "x"
        self.refused(a, "counter has unknown fields name")

    def test_text_lengths_and_counts(self):
        a = good_answer()
        a["analysis"]["well"] = ["x" * 91]
        self.refused(a, "analysis well line 1 is 91 characters; at most 90")
        a = good_answer()
        a["analysis"]["open"] = ["a", "b", "c"]
        self.refused(a, "analysis open has 3 lines; at most 2")
        a = good_answer()
        a["analysis"]["comment"] = "y" * 241
        self.refused(a, "analysis comment is 241 characters; at most 240")
        a = good_answer()
        a["counter"]["why"] = ["a", "b", "c", "d"]
        self.refused(a, "counter why has 4 lines; at most 3")
        a = good_answer()
        a["analysis"]["well"] = ["  "]
        self.refused(a, "analysis well line 1 is empty")
        a = good_answer()
        a["analysis"]["well"] = [5]
        self.refused(a, "analysis well line 1 must be a text")

    def test_mod_safe_text(self):
        for ch in ("[b]", "<i>", "é", "\U0001f600", "{x}", "a_b", "\\"):
            a = good_answer()
            a["analysis"]["comment"] = f"plain {ch} text"
            self.refused(a, "analysis comment holds characters the mod cannot show")
        a = good_answer()
        a["analysis"]["comment"] = "Polinore’s “range” — 12…"
        ok, problems, norm = W.validate(a, self.req)
        self.assertTrue(ok, problems)
        self.assertEqual(norm["analysis"]["comment"], 'Polinore\'s "range" - 12...')

    def test_apostrophe_normalisation(self):
        a = good_answer()
        cards = a["counter"]["cards"]
        cards["Spellbound Bahig’udjin"] = cards.pop("Spellbound Bahig'udjin")
        cards["twin flames"] = cards.pop("Twin Flames")
        a["analysis"]["swaps"] = [{"out": ["Raptor’s Lift", 1], "in": ["Retribution", 1]}]
        ok, problems, norm = W.validate(a, self.req)
        self.assertTrue(ok, problems)
        self.assertIn("Spellbound Bahig'udjin", norm["counter"]["cards"])
        self.assertIn("Twin Flames", norm["counter"]["cards"])
        self.assertEqual(norm["analysis"]["swaps"][0]["out"], ["Raptor's Lift", 1])

    def test_unknown_card(self):
        a = good_answer()
        a["counter"]["cards"]["Twin Flame"] = 1
        self.refused(a, "unknown card 'Twin Flame'", "did you mean Twin Flames")
        a = good_answer()
        a["analysis"]["swaps"] = [{"out": ["Tarok Beast", 1], "in": ["Tarok Beasts", 1]}]
        self.refused(a, "swap 1 in: unknown card 'Tarok Beasts'")

    def test_copy_limits(self):
        a = good_answer()
        a["counter"]["cards"]["Twin Flames"] = 4
        a["counter"]["cards"].pop("Momentum Weaver")
        self.refused(a, "Twin Flames: 4 copies, a basic card allows 3")
        a = good_answer()
        a["counter"]["cards"]["Neutralizing Ward"] = 3
        a["counter"]["cards"].pop("Momentum Weaver")
        self.refused(a, "Neutralizing Ward: 3 copies, an elite card allows 2")
        a = good_answer()
        a["counter"]["cards"]["Demanifest"] = 2
        a["counter"]["cards"].pop("Momentum Weaver")
        self.refused(a, "Demanifest: 2 copies, a unique card allows 1")
        a = good_answer()
        a["counter"]["cards"]["Twin Flames"] = 0
        self.refused(a, "Twin Flames: copies must be a whole number of 1 or more")

    def test_counter_faction(self):
        a = good_answer()
        a["counter"]["cards"].pop("Momentum Weaver")
        a["counter"]["cards"]["Tarok Beast"] = 1
        self.refused(a, "Tarok Beast is Primal Blood", "bears Conclave of the Spheres")

    def test_counter_seeker_card_and_types(self):
        a = good_answer()
        a["counter"]["cards"].pop("Momentum Weaver")
        a["counter"]["cards"]["Polinore, Prime Archivist"] = 1
        self.refused(a, "Polinore, Prime Archivist is a seeker card, not a deck card")

    def test_counter_size(self):
        a = good_answer()
        a["counter"]["cards"].pop("Momentum Weaver")
        self.refused(a, "the deck holds 29 cards; it must hold 30 to 40")
        a = good_answer()
        a["counter"]["cards"].update({"Shatter": 3, "Salvage": 3, "Rewrite Destiny": 3, "Mind Harvest": 2})
        with_uses(a)  # (S409: a use line for each card added)
        ok, problems, norm = W.validate(a, self.req)  # 40 cards, 8 copies changed: legal
        self.assertTrue(ok, problems)
        self.assertEqual(norm["counter"]["changed"], 8)
        a["counter"]["cards"]["Liastrum Mindcage"] = 1
        self.refused(a, "the deck holds 41 cards; it must hold 30 to 40")

    def test_changed_copies_count(self):
        base = {"A": 3, "B": 2}
        self.assertEqual(W.changed_copies(base, base), 0)
        self.assertEqual(W.changed_copies(base, {"A": 2, "B": 2, "C": 1}), 1)  # one swapped
        self.assertEqual(W.changed_copies(base, {"A": 3, "B": 2, "C": 1}), 1)  # one added
        self.assertEqual(W.changed_copies(base, {"A": 3, "B": 1}), 1)  # one removed
        self.assertEqual(W.changed_copies(base, {"B": 2, "C": 3}), 3)  # three replaced
        self.assertEqual(W.changed_copies(base, {"A": 3, "B": 2, "C": 3}), 2)  # three added: ceil(3/2)
        self.assertEqual(W.changed_copies({}, {"A": 3, "B": 2}), 3)

    def test_ten_copies_is_the_bound(self):
        base = self.req.candidates[0]["cards"]
        new = dict(base)
        for n in ("Liastrum Accumulator", "Liastrum Stride", "Spellbound Gargoyle"):
            new.pop(n)  # 9 out
        new.pop("Amblis Transposition")  # 10 out
        new.update({"Shatter": 3, "Salvage": 3, "Rewrite Destiny": 3, "Neutralizing Ward": 1})  # 10 in
        self.assertEqual(W.changed_copies(base, new), 10)
        a = good_answer()
        a["counter"]["cards"] = new
        with_uses(a)  # (S409)
        ok, problems, _ = W.validate(a, self.req)
        self.assertTrue(ok, problems)
        new = dict(new)
        new.pop("Demanifest")
        new["Neutralizing Ward"] = 2
        self.assertEqual(W.changed_copies(base, new), 11)
        a["counter"]["cards"] = new
        self.refused(a, "counter changes 11 copies from candidate 1's list; at most 10")

    def test_based_on(self):
        a = good_answer()
        a["counter"]["based_on"] = "player4-oct-2026"
        self.assertTrue(W.validate(a, self.req)[0])
        a["counter"]["based_on"] = "1"
        self.assertTrue(W.validate(a, self.req)[0])
        a["counter"]["based_on"] = 0
        self.refused(a, "the candidates are numbered 1 to 3")
        a["counter"]["based_on"] = 4
        self.refused(a, "the candidates are numbered 1 to 3")
        a["counter"]["based_on"] = "nope"
        self.refused(a, "names no candidate")
        a["counter"]["based_on"] = None
        self.refused(a, "based_on must be")
        a["counter"]["based_on"] = True
        self.refused(a, "based_on must be")

    def test_counter_seeker(self):
        a = good_answer()
        a["counter"]["seeker"] = "morrida"
        self.refused(a, "counter seeker morrida differs from candidate 1's Seeker polinore")
        a["counter"]["seeker"] = "thundersteps"
        self.refused(a, "is the player's own Seeker")
        a["counter"]["seeker"] = "kar-mamok"
        self.refused(a, "counter seeker: unknown Seeker")

    def test_no_candidates(self):
        req = W.parse_request({"req_id": "n", "seeker": "thundersteps", "cards": box("thundersteps")})
        a = good_answer()
        a["req"] = "n"
        ok, problems, _ = W.validate(a, req)
        self.assertFalse(ok)
        self.assertIn("no candidate counter decks", " ".join(problems))

    def test_swaps(self):
        a = good_answer()
        a["analysis"]["swaps"] = [{"out": ["Tarok Beast", 4], "in": ["Retribution", 1]}]
        self.refused(a, "swap 1 takes out 4 Tarok Beast, but the player's list holds 3")
        a["analysis"]["swaps"] = [
            {"out": ["Tarok Beast", 2], "in": ["Retribution", 2]},
            {"out": ["Tarok Beast", 2], "in": ["Landshift", 2]},
        ]
        self.refused(a, "swap 2 takes out 2 Tarok Beast, but the player's list holds 1 after the swaps before it")
        a["analysis"]["swaps"] = [{"out": ["Tarok Beast", 1], "in": ["Twin Flames", 1]}]
        self.refused(a, "after the swaps the player's deck is not legal: Twin Flames is Conclave of the Spheres")
        a["analysis"]["swaps"] = [{"out": ["Tarok Beast", 1], "in": ["Adrenaline Rush", 1]}]
        self.refused(a, "after the swaps the player's deck is not legal: Adrenaline Rush: 4 copies")
        a["analysis"]["swaps"] = [{"out": ["Tarok Beast", 1], "in": ["Tarok Beast", 1]}]
        self.refused(a, "takes out and puts in the same card")
        a["analysis"]["swaps"] = [{"out": ["Tarok Beast", 1]}]
        self.refused(a, "must be an object with exactly out and in")
        a["analysis"]["swaps"] = [{"out": ["Tarok Beast"], "in": ["Retribution", 1]}]
        self.refused(a, "swap 1 out must be [card name, copies]")
        a["analysis"]["swaps"] = [{"out": ["Tarok Beast", 1], "in": ["Retribution", 1]}] * 5
        self.refused(a, "analysis swaps has 5 swaps; at most 4")
        a["analysis"]["swaps"] = [{"out": ["Tarok Beast", 1], "in": ["Polinore, Prime Archivist", 1]}]
        self.refused(a, "Polinore, Prime Archivist is a seeker card")
        a["analysis"]["swaps"] = [{"out": {"card": "Tarok Beast", "n": 1}, "in": {"card": "Retribution", "n": 1}}]
        self.assertTrue(W.validate(a, self.req)[0])

    def test_problems_name_every_fault_at_once(self):
        a = good_answer()
        a["analysis"]["well"] = ["x" * 95]
        a["counter"]["cards"]["Twin Flames"] = 5
        problems = self.refused(a, "at most 90", "Twin Flames: 5 copies")
        self.assertGreaterEqual(len(problems), 2)


# ------------------------------------------------------------------------------------------- legality and parity
BROKEN = {
    "29 cards": ("thundersteps", lambda c: c.update({"Tarok Beast": c["Tarok Beast"] - 1})),
    "51 cards": ("thundersteps", lambda c: c.update({"Trample Through": 2, "Hunter's Sense": 3, "Landshift": 2,
                                                       "Primal Totem": 3, "Retribution": 2, "Great Shield": 3,
                                                       "Amulet of Vigor": 3, "Tear of Gold": 3})),
    "4 copies of a basic": ("thundersteps", lambda c: c.update({"Tarok Beast": 4})),
    "3 of an elite": ("thundersteps", lambda c: c.update({"Boneclaw Raider": 3})),
    "2 of a unique": ("thundersteps", lambda c: c.update({"Ymirian Rage": 2})),
    "a Seeker card": ("thundersteps", lambda c: c.update({"Thundersteps": 1})),
    "a Legacy card": ("thundersteps", lambda c: c.update({"Storm's Eye": 1})),
    "an unknown name": ("thundersteps", lambda c: c.update({"Not A Card": 1})),
    "zero copies": ("thundersteps", lambda c: c.update({"Tarok Beast": 0})),
}  # fmt: skip


class TestLegal(unittest.TestCase):
    def test_every_shipped_list_is_legal(self):
        for seeker, label, cards in shipped():
            self.assertEqual(W.legal(seeker, cards), [], label)

    def test_parity_with_check_list(self):
        gdb = gdl_db()
        fixtures = [(s, label, c, True) for s, label, c in shipped()]
        for label, (seeker, mutate) in BROKEN.items():
            cards = dict(COMMUNITY["thundersteps"]["veloma-oct-2026"]["cards"])
            mutate(cards)
            fixtures.append((seeker, label, cards, False))
        off = dict(COMMUNITY["thundersteps"]["veloma-oct-2026"]["cards"])
        off["Twin Flames"] = 1
        off["Tarok Beast"] -= 1
        self.assertTrue(len(fixtures) >= 30)
        for seeker, label, cards, expect in fixtures:
            try:
                check_list(cards, label, gdb)
                theirs = True
            except DeckListError:
                theirs = False
            ours = not W.legal(seeker, cards, factions=False)
            self.assertEqual(ours, theirs, label)
            self.assertEqual(ours, expect, label)
        # the faction rule is this module's alone
        check_list(off, "off-sigil", gdb)
        self.assertEqual(W.legal("thundersteps", off, factions=False), [])
        self.assertIn("Twin Flames is Conclave of the Spheres", " ".join(W.legal("thundersteps", off)))

    def test_messages(self):
        c = dict(COMMUNITY["thundersteps"]["veloma-oct-2026"]["cards"])
        c["Tarok Beast"] = 4
        self.assertIn("Tarok Beast: 4 copies, a basic card allows 3", W.legal("thundersteps", c))
        self.assertIn("the deck holds 31 cards; it must hold 32 to 40", W.legal("thundersteps", c, 32, 40))
        self.assertIn("unknown Seeker", W.legal("nobody", c)[0])
        self.assertEqual(W.legal("thundersteps", {}), ["the deck holds no cards"])

    def test_a_card_bearing_two_sigils_needs_both(self):
        # fix round: Jonru's Collector bears Conclave and Legion (data/seeker_sigils.json _cards); the card data one
        col = "Jonru's Collector"
        self.assertEqual(["Conclave of the Spheres", "Legion of the Fallen"], W.card_sigils(col))
        self.assertEqual(["Conclave of the Spheres"], W.card_sigils("Twin Flames"))
        self.assertEqual([], W.card_sigils("Scout's Boots"))
        pol = dict(COMMUNITY["polinore"][next(iter(COMMUNITY["polinore"]))]["cards"])
        self.assertEqual([], W.legal("polinore", pol))
        pol[col] = 3
        probs = [p for p in W.legal("polinore", pol, 30, 60) if col in p]
        self.assertEqual(1, len(probs), probs)
        self.assertIn("Legion of the Fallen", probs[0])
        self.assertNotIn(col, W.pool_text("polinore"))
        self.assertIn(col, W.pool_text("jonru"))
        jon = dict(COMMUNITY["jonru"][next(iter(COMMUNITY["jonru"]))]["cards"])
        self.assertEqual(3, jon.get(col))
        self.assertEqual([], W.legal("jonru", jon))

    def test_factionless_goes_everywhere(self):
        db = W.card_db()
        boots = "Scout's Boots"
        self.assertFalse(db[boots].get("faction"))
        for key in W.SEEKER_KEYS:
            self.assertIn(boots, W.pool_text(key))


# --------------------------------------------------------------------------------------------------- reply, guide
class TestReplyAndGuide(Base):
    def test_reply_shape(self):
        ok, problems, norm = W.validate(good_answer(), self.req)
        self.assertTrue(ok, problems)
        r = W.answer_for_mod(norm)
        self.assertEqual(set(r), {"req_id", "analysis", "counter"})
        self.assertEqual(set(r["analysis"]), {"well", "open", "comment", "swaps"})
        self.assertEqual(
            r["analysis"]["swaps"],
            [{"out_card": "Choice of Brutality", "out_n": 1, "in_card": "Retribution", "in_n": 1}],
        )
        # (AMENDED S409: the building agent's use lines for the cards it adds go to the mod, and on to Hard)
        self.assertEqual(set(r["counter"]), {"seeker", "based_on", "name", "kind", "cards", "why", "uses"})
        self.assertEqual({"Crackling Trap", "Neutralizing Ward"}, set(r["counter"]["uses"]))
        self.assertEqual(r["counter"]["name"], "player4-oct-2026")
        self.assertEqual(sum(r["counter"]["cards"].values()), 30)
        a = good_answer()
        del a["analysis"]
        r = W.answer_for_mod(W.validate(a, self.req)[2])
        self.assertNotIn("analysis", r)

    def test_reply_under_24_kb_with_a_40_card_counter(self):
        a = good_answer()
        a["analysis"]["well"] = ["W" * 90, "W" * 90]
        a["analysis"]["open"] = ["O" * 90, "O" * 90]
        a["analysis"]["comment"] = "C" * 240
        a["analysis"]["swaps"] = [{"out": ["Tarok Beast", 1], "in": ["Retribution", 1]}] * 1 + [
            {"out": ["Cabra Mauler", 1], "in": ["Landshift", 1]},
            {"out": ["Spirit Shaman", 1], "in": ["Primal Totem", 1]},
            {"out": ["Paxos Gorehorn", 1], "in": ["Hunter's Sense", 1]},
        ]
        a["counter"]["cards"].update({"Shatter": 3, "Salvage": 3, "Rewrite Destiny": 3, "Liastrum Mindcage": 1})
        a["counter"]["cards"].pop("Momentum Weaver")
        a["counter"]["cards"]["Amblis Transposition"] = 1
        a["counter"]["why"] = ["Y" * 90] * 3
        with_uses(a)  # (S409: each use line at its cap)
        a["counter"]["uses"] = {n: "U" * W.USE_MAX for n in a["counter"]["uses"]}
        ok, problems, norm = W.validate(a, self.req)
        self.assertTrue(ok, problems)
        self.assertEqual(sum(norm["counter"]["cards"].values()), 40)
        r = W.answer_for_mod(norm)
        size = len(json.dumps(r, separators=(",", ":")).encode("utf-8"))
        print(f"\nreply size with a 40-card counter: {size} bytes")
        self.assertLess(size, 24 * 1024)

    def test_guide(self):
        g = W.guide_text()
        self.assertTrue(g.startswith("# Deck Workshop: operating guide"))
        self.assertIn("# Deck building and counter building for Malediction", g)
        self.assertLess(g.index("operating guide"), g.index("Deck building and counter building"))
        for credit in ("Malediction Stats", "malediction.gg", "Seekers of the Malediction"):
            self.assertIn(credit, GUIDE)
        print(f"\nguide_text: {len(g)} characters (WORKSHOP_GUIDE.md {len(GUIDE)})")

    def test_guide_example_matches_the_text(self):
        """The prose before the example says what the example changes; hold it to the numbers."""
        ex = worked_example()
        base = self.req.candidates[0]["cards"]
        self.assertEqual(W.changed_copies(base, ex["counter"]["cards"]), 3)
        self.assertEqual(ex["req"], "example-1")


# -------------------------------------------------------------------------------------------- no clock, no network
class TestPurity(unittest.TestCase):
    SRC = (HERE / "workshop.py").read_text(encoding="utf-8")

    def test_source_names_no_clock_or_network(self):
        for word in (r"\bimport time\b", r"\btime\.", r"\bdatetime\b", r"\bsocket\b", r"\burllib\b", r"\bhttp",
                     r"\brequests\b", r"\brandom\b", r"\buuid\b", r"\bos\.environ\b"):  # fmt: skip
            self.assertIsNone(re.search(word, self.SRC), word)

    def test_calls_read_no_clock(self):
        def boom(*_a, **_k):
            raise AssertionError("a clock was read")

        with mock.patch.object(time, "time", boom), mock.patch.object(time, "monotonic", boom):
            store = W.Store()
            req = store.new_request(example_body(), now=1)
            W.request_text(req)
            store.submit(good_answer(), now=2)
            store.state("example-1")
            W.guide_text()
            W.pool_text("polinore")


if __name__ == "__main__":
    unittest.main()
