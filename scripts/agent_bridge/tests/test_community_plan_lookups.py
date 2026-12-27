"""Step 12, the `plan` community mode: the seeded game plan and its round line (game_plan.py), the community plays after
the combos sheet (combos.py) and the matchup trailer on `threats deck` (threats.py). Each takes the community data as a
parameter (already loaded); with none given every output is what it was.

    python -m unittest tests.test_community_plan_lookups      (from scripts/agent_bridge)
"""

from __future__ import annotations

import copy
import json
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import combos as CB  # noqa: E402
import core as C  # noqa: E402
import game_plan as G  # noqa: E402
import threats as T  # noqa: E402
from test_game_plan import PLAN_FIX, SPEC_GAME, SPEC_SETUP, fake_parse, view_ctx  # noqa: E402
from test_threats import REAL_STATES, standard_answer  # noqa: E402

PLAN = json.loads((HERE / "COMMUNITY_PLAN.json").read_text(encoding="utf-8"))
COMBOS = json.loads((HERE / "COMBOS_COMMUNITY.json").read_text(encoding="utf-8"))
MATCHUPS = json.loads((HERE / "MATCHUPS_COMMUNITY.json").read_text(encoding="utf-8"))
KEYS = ("sigrith", "auric", "thundersteps", "ingor", "vorendal", "morrida", "polinore", "londriel", "griza", "liena")
KEYS += ("nartak", "jonru")


def deck_of(key: str) -> dict:
    """A box deck's 30 deck cards as core lists them (its Seeker and Legacy apart)."""
    db = T._db()
    return {n: c for n, c in C.standard_deck(key).items() if db[n]["card_type"] not in ("seeker", "legacy")}


def extra_of(key: str) -> list:
    db = T._db()
    return [n for n in C.standard_deck(key) if db[n]["card_type"] in ("seeker", "legacy")]


# ------------------------------------------------------------------------------------------------ the seeded plan
class TestSeed(unittest.TestCase):
    def test_no_data_no_seed(self):
        self.assertIsNone(G.make_seed(None, "nartak"))

    def test_a_seekers_seed_holds_its_fields_and_the_general_items(self):
        s = G.make_seed(PLAN, "nartak")
        e = PLAN["nartak"]
        self.assertEqual(s["fields"], {f: e[f] for f in ("role", "r1", "r2", "r3", "r4")})
        self.assertEqual(s["timing"], e["seeker_timing"])
        self.assertEqual(s["carriers"], e["carriers"])
        self.assertEqual([g["id"] for g in s["general"]], [g["id"] for g in PLAN["general"]["items"]])

    def test_a_null_round_is_left_out(self):
        s = G.make_seed(PLAN, "thundersteps")
        self.assertNotIn("r3", s["fields"])
        self.assertEqual(s["fields"]["r4"], PLAN["thundersteps"]["r4"])

    def test_a_seeker_without_an_entry_gets_the_general_items_only(self):
        s = G.make_seed(PLAN, "sigrith")
        self.assertEqual(s["fields"], {})
        self.assertIsNone(s["timing"])
        self.assertTrue(s["general"])

    def test_an_excluded_general_item_is_left_out_for_that_seeker(self):
        # decision 1: Polinore's entry excludes S10 (his guide activates him first)
        self.assertEqual(PLAN["polinore"]["exclude"], ["S10"])
        self.assertNotIn("S10", [g["id"] for g in G.make_seed(PLAN, "polinore")["general"]])
        self.assertIn("S10", [g["id"] for g in G.make_seed(PLAN, "nartak")["general"]])
        data = copy.deepcopy(PLAN)
        data["nartak"]["exclude"] = ["S8", "S11"]
        self.assertEqual([g["id"] for g in G.make_seed(data, "nartak")["general"]], ["S7-beacons", "S16", "S10"])

    def test_seed_ids_pinned(self):
        # R29: the start block's ids, literal (the role / round / timing / carriers ids, then the general items)
        self.assertEqual(
            G.seed_ids(G.make_seed(PLAN, "nartak")),
            ["P-nartak-2", "P-nartak-3", "P-nartak-4", "P-nartak-5", "P-nartak-6", "P-nartak-12", "P-nartak-14"]
            + ["P-nartak-7", "P-nartak-15", "P-nartak-8", "P-nartak-10", "P-nartak-11"]
            + ["S8", "S7-beacons", "S16", "S11", "S10"],
        )
        self.assertEqual(
            G.seed_ids(G.make_seed(PLAN, "polinore"))[-4:], ["S8", "S7-beacons", "S16", "S11"], "S10 excluded"
        )
        self.assertEqual(G.seed_ids(G.make_seed(PLAN, "sigrith")), ["S8", "S7-beacons", "S16", "S11", "S10"])
        self.assertEqual(G.seed_ids(None), [])


class TestStartLines(unittest.TestCase):
    def test_the_block_holds_role_rounds_timing_carriers_and_the_general_lines(self):
        s = G.make_seed(PLAN, "nartak")
        lines = G.game_start_lines(s)
        text = "\n".join(lines)
        self.assertTrue(lines[0].startswith(G.START_PREFIX + "COMMUNITY STARTING PLAN (suggestions; yours to change)"))
        e = PLAN["nartak"]
        for f in ("r1", "r2", "r3", "r4", "seeker_timing", "carriers"):
            self.assertIn(e[f], text, f)
        self.assertIn("  role: press", lines)
        self.assertIn("  r4 (R4 and later): " + e["r4"], lines)
        for g in PLAN["general"]["items"]:
            self.assertIn(g["text"], text, g["id"])
        self.assertIn("  any Seeker, R1-R2: " + PLAN["general"]["items"][1]["text"], lines)
        self.assertIn("  any Seeker, R2-R4+: " + PLAN["general"]["items"][3]["text"], lines)
        # R27(b): a seed with fields says the role / rounds can be replaced
        self.assertIn("role:, r1: to r4: replace those below", lines[0])

    def test_a_seeker_without_an_entry_has_no_role_line(self):
        lines = G.game_start_lines(G.make_seed(PLAN, "auric"))
        text = "\n".join(lines)
        self.assertFalse([ln for ln in lines if ln.startswith(("  role:", "  r1", "  Seeker:", "  carriers:"))])
        self.assertIn(PLAN["general"]["items"][0]["text"], text)
        # R27(b): no role or round to replace: the head does not promise one
        self.assertNotIn("role:", lines[0])
        self.assertNotIn("r1:", lines[0])
        self.assertNotIn("kept from here", lines[0])
        self.assertIn("COMMUNITY STARTING PLAN", lines[0])

    def test_an_excluded_item_is_not_in_the_start_block(self):
        text = "\n".join(G.game_start_lines(G.make_seed(PLAN, "polinore")))
        s10 = next(g["text"] for g in PLAN["general"]["items"] if g["id"] == "S10")
        self.assertNotIn(s10, text)
        self.assertIn(s10, "\n".join(G.game_start_lines(G.make_seed(PLAN, "nartak"))))

    def test_no_seed_no_block(self):
        self.assertEqual(G.game_start_lines(None), [G.GAME_START_LINE])


def book(seed=True, key="nartak") -> G.PlanBook:
    b = G.PlanBook(parse_rule=fake_parse, seed=G.make_seed(PLAN, key) if seed else None)
    ok, reply = b.write_setup(SPEC_SETUP, view_ctx(), 1, 1)
    assert ok, reply
    return b


class TestWriteGame(unittest.TestCase):
    def test_without_a_seed_a_round_field_is_an_unknown_field(self):
        b = book(seed=False)
        ok, reply = b.write_game(SPEC_GAME + "\nr2: kill E2 first", view_ctx(), 1, 9)
        self.assertTrue(ok, reply)
        self.assertIn("unknown field 'r2'", reply)
        self.assertNotIn("r2", b.game.fields)
        self.assertNotIn("community", reply)

    def test_the_fields_left_out_are_filled_from_the_seed_and_named(self):
        b = book()
        ok, reply = b.write_game(SPEC_GAME + "\nr2: kill Citadel Crossbowman with two charges in R2", view_ctx(), 1, 9)
        self.assertTrue(ok, reply)
        e = PLAN["nartak"]
        self.assertEqual(b.game.fields["r2"], "kill Citadel Crossbowman with two charges in R2")
        for f in ("role", "r3", "r4"):
            self.assertEqual(b.game.fields[f], e[f], f)
        self.assertIn("from the community starting plan: role, r3, r4 ", reply)
        ev = [x for x in b.drain_events() if x["event"] == "game_write"][0]
        self.assertEqual(ev["seeded"], ["role", "r3", "r4"])

    def test_r1_is_kept_from_the_setup_plan(self):
        # R5: the setup plan's r1 (written before the seed is shown) is the game plan's r1, never shadowed by the seed's
        b = book()
        setup_r1 = b.setup.fields["r1"]
        ok, reply = b.write_game(SPEC_GAME, view_ctx(), 1, 9)
        self.assertTrue(ok, reply)
        self.assertEqual(b.game.fields["r1"], setup_r1)
        self.assertIn("\nr1 kept from your setup plan", reply)
        ev = [x for x in b.drain_events() if x["event"] == "game_write"][0]
        self.assertEqual((ev["seeded"], ev["kept"]), (["role", "r2", "r3", "r4"], ["r1"]))
        self.assertIn("from the community starting plan: role, r2, r3, r4 ", reply)
        self.assertEqual(b.seeded, ["role", "r2", "r3", "r4"])
        self.assertNotIn(PLAN["nartak"]["r1"], b.text())
        # no setup plan, or one with no r1: the seed's r1
        z = G.PlanBook(parse_rule=fake_parse, seed=G.make_seed(PLAN, "nartak"))
        ok, reply = z.write_game(SPEC_GAME, view_ctx(), 1, 9)
        self.assertEqual(z.game.fields["r1"], PLAN["nartak"]["r1"])
        self.assertNotIn("kept from your setup plan", reply)
        self.assertEqual(z.seeded, ["role", "r1", "r2", "r3", "r4"])
        # the agent's own r1 in the game plan wins over both
        b = book()
        ok, reply = b.write_game(SPEC_GAME + "\nr1: Cabra Mauler to husk_2 in R1", view_ctx(), 1, 9)
        self.assertEqual(b.game.fields["r1"], "Cabra Mauler to husk_2 in R1")
        self.assertNotIn("kept from your setup plan", reply)

    def test_the_seed_fields_do_not_count_against_the_plans_cap(self):
        b = book()
        ok, reply = b.write_game(SPEC_GAME, view_ctx(), 1, 9)
        self.assertTrue(ok, reply)
        self.assertIn(f"({b.game.chars():,} of {G.GAME_CAP:,} characters", reply)
        base = book(seed=False)
        base.write_game(SPEC_GAME, view_ctx(), 1, 9)
        self.assertEqual(b.game.chars(), base.game.chars())

    def test_the_seed_fields_have_caps_of_their_own(self):
        longest = max((len(e[f]) for k, e in PLAN.items() if isinstance(e, dict) for f in G.SEED_FIELDS if e.get(f)))
        self.assertLessEqual(longest, G.SEED_CAPS["r1"], "every seed text fits its own cap")
        b = book()
        ok, reply = b.write_game(SPEC_GAME + "\nr2: kill E2 in R2 " + "x" * 190, view_ctx(), 1, 9)
        self.assertTrue(ok, reply)
        self.assertIn("dropped (1): r2: 204 characters, over 200", reply)
        self.assertEqual(b.game.fields["r2"], PLAN["nartak"]["r2"], "over its cap: dropped, then the seed's")
        ok, reply = book().write_game(SPEC_GAME + "\nr2: kill E2 in R2 " + "x" * 160, view_ctx(), 1, 9)
        self.assertNotIn("dropped", reply)

    def test_a_round_field_never_pushes_a_main_field_out(self):
        # every main field at its cap (898 characters) and four rounds of the agent's own (1,697 in all): nothing is
        # dropped, and the reply counts the main fields only
        def pad(t, cap):
            while len(t) + 3 <= cap:
                t += " R2"
            return t

        main = {
            "win": pad("claims on husk_2 and husk_4, 40 by R6", 200),
            "targets": pad("Sigrith Andravos, Citadel Crossbowman", 160),
            "carrier": pad("Cabra Mauler", 80),
            "echo": pad("keep 3 for Rebounding Throw", 100),
            "husks": pad("take husk_2, husk_4", 160),
            "note": pad("Primal Totem behind", 160),
        }
        rounds = {f: pad(f"kill E2 in {f}", 195) for f in ("r1", "r2", "r3", "r4")}
        b = book()
        ok, reply = b.write_game("\n".join(f"{k}: {v}" for k, v in {**main, **rounds}.items()), view_ctx(), 1, 9)
        self.assertTrue(ok, reply)
        self.assertTrue(reply.startswith("plan game: stored as v2 (898 of 1,200 characters; no rules)"), reply)
        self.assertNotIn("dropped", reply)
        self.assertEqual({k: b.game.fields[k] for k in main}, main)

    def test_an_adopted_seed_text_passes_the_copy_check(self):
        e = PLAN["nartak"]
        # the seed text in the copy check's sources (the strongest case: every 3-gram of it found)
        ctx = view_ctx(sheet_text=e["r2"] + "\n" + e["r3"])
        b = book()
        # r3's seed has two sentences that name nothing of this game: adopted whole, it is not refused for that either
        ok, reply = b.write_game(SPEC_GAME + "\nr2: " + e["r2"] + "\nr3: " + e["r3"], ctx, 1, 9)
        self.assertTrue(ok, reply)
        self.assertNotIn("dropped", reply)
        self.assertEqual((b.game.fields["r2"], b.game.fields["r3"]), (e["r2"], e["r3"]))
        self.assertIn("from the community starting plan: role, r4 ", reply)
        # a text that differs from the seed is checked as before: the copy is dropped (then refilled from the seed)
        ok, reply = book().write_game(SPEC_GAME + "\nr2: " + e["r2"] + " Then in R3 more.", ctx, 1, 9)
        self.assertTrue(ok, reply)
        dropped = reply.split("dropped (", 1)[-1]
        self.assertTrue(dropped.startswith("1): r2: "), dropped)
        self.assertIn("copied from the handbook", dropped)
        self.assertIn("from the community starting plan: role, r2, r3, r4 ", reply)
        # the same text without a seed: the generic check refuses nartak r1's seed (the exemption is the seed's alone)
        why = G.GamePlan.check_field("r1", e["r1"], G.PlanCtx(view_ctx()))
        self.assertIn("names nothing of this game", why)

    def check(self, key, field, text):
        seed = G.make_seed(PLAN, key)
        return G.GamePlan.check_field(field, text, G.PlanCtx({**view_ctx(), "seed_fields": seed["fields"]}))

    def test_a_seed_text_adopted_with_small_edits_is_not_refused(self):
        # R4 / decision 9: the generic-sentence check does not count the seed's own sentences, edited a little
        n1, j1 = PLAN["nartak"]["r1"], PLAN["jonru"]["r1"]
        self.assertIsNone(self.check("nartak", "r1", n1))
        self.assertIsNone(self.check("nartak", "r1", n1.rstrip(".")), "the final period dropped")
        self.assertIsNone(self.check("nartak", "r1", "Plan: " + n1), "a prefix")
        self.assertIn(" your ", j1)
        self.assertIsNone(self.check("jonru", "r1", j1.replace(" your ", " my ")), "a word changed")
        self.assertIsNone(self.check("jonru", "r3", PLAN["jonru"]["r3"].replace("; the next Refresh reloads", "")))
        # both of jonru r1's game-free sentences edited a little (about three in four of their word 3-grams kept)
        self.assertIn("spread units for", j1)
        both = j1.replace("spread units for", "spread my units for").replace(" your ", " my ")
        self.assertIsNone(self.check("jonru", "r1", both))
        # the seed plus one game-specific sentence is stored with the agent's own text
        b = book()
        own = n1 + " Take husk_2 first."
        ok, reply = b.write_game(SPEC_GAME + "\nr1: " + own, view_ctx(), 1, 9)
        self.assertTrue(ok, reply)
        self.assertNotIn("dropped", reply)
        self.assertEqual(b.game.fields["r1"], own)

    def test_generic_sentences_of_the_agents_own_still_count(self):
        n1 = PLAN["nartak"]["r1"]
        # the seed's sentences do not count, two new ones that name nothing of this game do
        why = self.check("nartak", "r1", n1 + " Play well. Be bold.")
        self.assertIn('"Be bold." names nothing of this game', why)
        self.assertIn("this one holds 2", why)
        # one is allowed, as without a seed
        self.assertIsNone(self.check("nartak", "r1", n1 + " Play well."))
        # another field's seed does not exempt (r2's text written as r1)
        why = self.check("jonru", "r1", PLAN["jonru"]["r2"])
        self.assertIn("names nothing of this game", why)
        # a sentence that only shares a few words with the seed is the agent's own
        why = self.check("jonru", "r1", "Plan which cards go where. Spread out for options and wait.")
        self.assertIn("names nothing of this game", why)
        # one 3-gram in ten from the seed is not the seed's sentence
        why = self.check(
            "jonru", "r1", "Spread units for a wide front and hold. Plan which unit to lose and when to go."
        )
        self.assertIn("this one holds 2", why)

    def test_without_a_seed_the_text_checks_are_what_they_were(self):
        n1 = PLAN["nartak"]["r1"]
        for t in (n1, n1.rstrip("."), "Plan: " + n1):
            self.assertEqual(
                G.GamePlan.check_field("r1", t, G.PlanCtx(view_ctx())), G.text_checks("r1", t, G.PlanCtx(view_ctx()))
            )
            self.assertIn("names nothing of this game", G.text_checks("r1", t, G.PlanCtx(view_ctx())))

    def test_a_refused_write_keeps_the_seed(self):
        b = book()
        ok, _ = b.write_game("win: Press every round.", view_ctx(), 1, 9)
        self.assertFalse(ok)
        self.assertIsNone(b.game)
        self.assertEqual(b.seed["fields"]["r2"], PLAN["nartak"]["r2"])
        self.assertIn(PLAN["nartak"]["r2"], b.round_line(2))

    def test_without_a_seed_the_reply_and_store_are_what_they_were(self):
        a, z = book(seed=False), G.PlanBook(parse_rule=fake_parse)
        z.write_setup(SPEC_SETUP, view_ctx(), 1, 1)
        self.assertEqual(a.write_game(SPEC_GAME, view_ctx(), 1, 9), z.write_game(SPEC_GAME, view_ctx(), 1, 9))
        self.assertEqual(a.to_dict(), z.to_dict())
        self.assertNotIn("seed", a.to_dict())
        self.assertEqual([("seeded" in e) for e in a.drain_events()], [False, False])
        self.assertEqual(a.text(), z.text())
        self.assertEqual(a.summary(), z.summary())


GI = {g["id"]: g for g in PLAN["general"]["items"]}


def gtext(i: str) -> str:
    return GI[i]["text"]


class TestRoundLine(unittest.TestCase):
    """Decision 1: a general item in the start block and at most once more (the line of the first round of its range,
    when that is R2 or later); the Seeker's round once, in that round; r4 once, at R4, labelled R4+; no line when
    nothing is new."""

    def test_once_a_round_from_round_2(self):
        b = book()
        self.assertIsNone(b.round_line(1))
        line = b.round_line(2, 20)
        self.assertTrue(line.startswith("PLAN R2: " + PLAN["nartak"]["r2"]), line)
        self.assertTrue(line.endswith("(community suggestion; plan amend r2: ... to change it)"), line)
        self.assertIsNone(b.round_line(2, 21), "once a round")
        self.assertIsNotNone(b.round_line(3, 30))

    def test_the_round_2_line_holds_only_the_items_starting_in_round_2(self):
        b = book()
        r2 = b.round_line(2)
        self.assertEqual(
            r2,
            "PLAN R2: "
            + " ".join([PLAN["nartak"]["r2"], gtext("S11"), gtext("S10")])
            + " (community suggestion; plan amend r2: ... to change it)",
        )
        for i in ("S8", "S7-beacons", "S16"):
            self.assertNotIn(gtext(i), r2, "a round-1 item is said in the start block only")

    def test_no_general_item_is_repeated(self):
        b = book()
        r3 = b.round_line(3)
        self.assertEqual(
            r3, "PLAN R3: " + PLAN["nartak"]["r3"] + " (community suggestion; plan amend r3: ... to change it)"
        )
        for key in KEYS:
            seen = {}
            bk = book(key=key)
            for r in range(2, 9):
                _t, ids, _own = bk.round_text(r)
                for i in ids:
                    if i in GI:
                        self.assertNotIn(i, seen, (key, i, r, seen.get(i)))
                        seen[i] = r
                        self.assertEqual(r, GI[i]["rounds"][0], (key, i))

    def test_seed_general_says_round_1_items_nowhere(self):
        seed = G.make_seed(PLAN, "nartak")
        self.assertEqual(G.seed_general(seed, 1), [])
        self.assertEqual([g["id"] for g in G.seed_general(seed, 2)], ["S11", "S10"])
        self.assertEqual(G.seed_general(seed, 3), [])

    def test_r4_once_at_round_4_labelled_r4_plus(self):
        b = book()
        line = b.round_line(4)
        self.assertEqual(
            line, "PLAN R4+: " + PLAN["nartak"]["r4"] + " (community suggestion; plan amend r4: ... to change it)"
        )
        for r in (5, 6, 9):
            self.assertIsNone(b.round_line(r), r)
            self.assertEqual(b.round_text(r), (None, [], False), r)
        self.assertEqual(b.round_lines, 1)

    def test_a_round_with_nothing_new_gets_no_line(self):
        b = book(key="sigrith")  # no entry: general items only
        line = b.round_line(2)
        self.assertEqual(line, "PLAN R2: " + gtext("S11") + " " + gtext("S10") + " (community suggestion)")
        self.assertNotIn("plan amend", line, "R27(a): nothing in the line can be amended")
        for r in (3, 4, 5):
            self.assertIsNone(b.round_line(r), r)
        t = book(key="thundersteps")  # r3 null: no Seeker part, and no general item starts in R3
        self.assertIsNone(t.round_line(3))
        self.assertTrue(t.round_line(4).startswith("PLAN R4+: " + PLAN["thundersteps"]["r4"]))

    def test_an_excluded_item_is_left_out_of_the_round_line(self):
        _t, ids, _own = book(key="polinore").round_text(2)
        self.assertEqual(ids, PLAN["polinore"]["ids"]["r2"] + ["S11"])
        self.assertNotIn(gtext("S10"), book(key="polinore").round_line(2))

    def test_the_agents_own_round_text_is_shown(self):
        b = book()
        b.write_game(SPEC_GAME + "\nr3: Sigrith Andravos dies in R3 to two charges", view_ctx(), 1, 9)
        line = b.round_line(3)
        self.assertEqual(line, "PLAN R3: Sigrith Andravos dies in R3 to two charges (plan amend r3: ... to change it)")

    def test_no_seed_no_line(self):
        b = book(seed=False)
        b.write_game(SPEC_GAME, view_ctx(), 1, 9)
        for r in range(1, 8):
            self.assertIsNone(b.round_line(r))
        self.assertEqual([e["event"] for e in b.drain_events()], ["setup_write", "game_write"])

    def test_the_line_is_recorded_with_its_ids(self):
        b = book()
        b.drain_events()
        line = b.round_line(2, 20)
        ev = b.drain_events()
        self.assertEqual(len(ev), 1)
        self.assertEqual(ev[0]["event"], "round_line")
        self.assertEqual((ev[0]["round"], ev[0]["decision"]), (2, 20))
        self.assertEqual(ev[0]["ids"], ["P-nartak-5", "P-nartak-6", "P-nartak-12", "S11", "S10"])
        self.assertEqual((ev[0]["own"], ev[0]["chars"]), (False, len(line)))
        b.round_line(4, 40)
        self.assertEqual(b.drain_events()[0]["ids"], ["P-nartak-7", "P-nartak-15"])

    def test_the_agents_own_round_carries_the_general_ids_only(self):
        b = book()
        b.write_game(SPEC_GAME + "\nr2: kill Citadel Crossbowman with two charges in R2", view_ctx(), 1, 9)
        b.drain_events()
        b.round_line(2, 20)
        ev = b.drain_events()[0]
        self.assertEqual((ev["ids"], ev["own"]), (["S11", "S10"], True))


class TestReshowAndRoundLine(unittest.TestCase):
    """R7: a re-show in a round whose line was said does not repeat it; a re-show before the line says it once, through
    round_line (its trail row and count)."""

    def setUp(self):
        self.snap = G.snapshot(PLAN_FIX["views"]["110"])
        self.now = G.snapshot(PLAN_FIX["views"]["350"])  # round 3
        self.ch = [("lead", "mastery lead +10 -> -14")]

    def written(self, key="nartak"):
        b = book(key=key)
        b.write_game(SPEC_GAME, view_ctx(), 1, 9, snap=self.snap)
        b.drain_events()
        return b

    def test_reshow_then_line(self):
        b = self.written()
        expect = b.round_text(3)[0]
        block = G.reshow_block(b, self.now, self.ch, 33)
        self.assertEqual(block.split("\n")[-1], "  " + expect)
        self.assertTrue(expect.startswith("PLAN R3: " + PLAN["nartak"]["r3"]))
        ev = b.drain_events()
        self.assertEqual([(e["event"], e["round"], e["decision"]) for e in ev], [("round_line", 3, 33)])
        self.assertEqual(ev[0]["ids"], ["P-nartak-6", "P-nartak-14"])
        self.assertEqual((b.round_said, b.round_lines), (3, 1))
        self.assertIsNone(b.round_line(3, 34), "said by the re-show")
        self.assertNotIn("PLAN R", G.reshow_block(b, self.now, self.ch, 35), "a second re-show")

    def test_line_then_reshow(self):
        b = self.written()
        self.assertIsNotNone(b.round_line(3, 31))
        b.drain_events()
        block = G.reshow_block(b, self.now, self.ch, 35)
        self.assertNotIn("PLAN R", block)
        self.assertEqual(b.drain_events(), [])
        self.assertEqual(b.round_lines, 1)

    def test_reshow_through_the_book(self):
        b = self.written()
        b.base = self.snap
        text = b.reshow(self.now, 3, 36)
        self.assertIn("  PLAN R3: ", text)
        self.assertEqual(
            [(e["event"], e["decision"]) for e in b.drain_events()], [("round_line", 36), ("check_shown", 36)]
        )

    def test_a_round_with_nothing_new_adds_nothing_to_a_reshow(self):
        b = self.written(key="sigrith")
        self.assertNotIn("PLAN R", G.reshow_block(b, self.now, self.ch, 33))
        self.assertEqual(b.drain_events(), [])

    def test_without_a_seed_the_block_is_what_it_was(self):
        plain = book(seed=False)
        plain.write_game(SPEC_GAME, view_ctx(), 1, 9, snap=self.snap)
        a = G.reshow_block(plain, self.now, self.ch)
        self.assertNotIn("PLAN R", a)
        self.assertEqual(a, G.reshow_block(plain, self.now, self.ch, 33))


class TestAmendAndKeep(unittest.TestCase):
    def test_amend_a_round_of_a_written_plan(self):
        b = book()
        b.write_game(SPEC_GAME, view_ctx(), 1, 9)
        self.assertIn("r3", b.seeded)
        ok, reply = b.apply("plan amend r3: Sigrith Andravos dies in R3", view_ctx(), 2, 20)
        self.assertEqual((ok, reply), (True, f"plan amended: v{b.v} (r3)"))
        self.assertEqual(b.game.fields["r3"], "Sigrith Andravos dies in R3")
        # R26: an amended field is no longer the seed's
        self.assertEqual(b.seeded, ["role", "r2", "r4"])
        self.assertEqual(b.summary()["community"]["seeded"], ["role", "r2", "r4"])

    def test_amend_a_round_with_no_game_plan_written(self):
        b = book()
        b.drain_events()
        ok, reply = b.apply("plan amend r3: Sigrith Andravos dies in R3", view_ctx(), 2, 20)
        self.assertTrue(ok, reply)
        self.assertEqual(b.game.fields["r3"], "Sigrith Andravos dies in R3")
        self.assertEqual(b.game.fields["r2"], PLAN["nartak"]["r2"])
        self.assertEqual(b.game.fields["r1"], b.setup.fields["r1"], "R5: the setup plan's r1")
        self.assertTrue(b.round_line(3).startswith("PLAN R3: Sigrith Andravos dies in R3"))
        # R26: the fields taken from the seed are named, recorded and counted; no win yet
        self.assertEqual(b.seeded, ["role", "r2", "r4"])
        self.assertEqual(
            reply,
            f"plan amended: v{b.v} (r3)\n{G.SEED_FROM}: role, r2, r4; r1 kept from your setup plan; no win yet (plan "
            "amend win: <text> adds it)",
        )
        ev = [e for e in b.drain_events() if e["event"] == "amend"][0]
        self.assertEqual(ev["seeded"], ["role", "r2", "r4"])
        self.assertEqual(b.summary()["community"]["seeded"], ["role", "r2", "r4"])

    def test_amend_with_no_plan_at_all(self):
        b = G.PlanBook(parse_rule=fake_parse, seed=G.make_seed(PLAN, "nartak"))
        ok, reply = b.apply("plan amend role: make them come", view_ctx(), 2, 20)
        self.assertTrue(ok, reply)
        self.assertEqual(b.seeded, ["r1", "r2", "r3", "r4"])
        self.assertIn(f"\n{G.SEED_FROM}: r1, r2, r3, r4; no win yet", reply)

    def test_a_refused_fresh_amend_stores_nothing(self):
        b = book()
        ok, reply = b.apply("plan amend r3: " + "x" * 300, view_ctx(), 2, 20)
        self.assertFalse(ok)
        self.assertIsNone(b.game)
        self.assertEqual(b.seeded, [])

    def test_without_a_seed_a_round_is_no_game_field(self):
        b = book(seed=False)
        b.write_game(SPEC_GAME, view_ctx(), 1, 9)
        ok, reply = b.apply("plan amend r3: Sigrith Andravos dies in R3", view_ctx(), 2, 20)
        self.assertFalse(ok)
        self.assertIn("'r3' is no field of your plan", reply)
        ok, reply = b.apply("plan amend targets: Citadel Crossbowman", view_ctx(), 2, 20)
        self.assertEqual(reply, f"plan amended: v{b.v} (targets)")
        self.assertNotIn("seeded", [e for e in b.drain_events() if e["event"] == "amend"][0])

    def test_the_book_round_trips_with_its_seed(self):
        b = book()
        b.write_game(SPEC_GAME, view_ctx(), 1, 9)
        b.round_line(2)
        b.round_line(3)
        d = json.loads(json.dumps(b.to_dict()))
        c = G.PlanBook.from_dict(d, parse_rule=fake_parse)
        self.assertEqual(c.seed, b.seed)
        self.assertIsNone(c.round_line(3), "the round's line was said before the carry")
        self.assertEqual(c.game.fields["r4"], PLAN["nartak"]["r4"])
        # R28 / R29: seeded and the round-line count survive the dict path
        self.assertEqual(c.seeded, ["role", "r2", "r3", "r4"])
        self.assertEqual(c.round_lines, 2)
        self.assertEqual(c.summary()["community"], {"seeded": ["role", "r2", "r3", "r4"], "round_lines": 2})
        self.assertEqual(c.to_dict(), d)

    def test_plan_shows_the_seed_while_no_game_plan_is_written(self):
        b = book()
        text = b.text()
        self.assertIn("COMMUNITY STARTING PLAN", text)
        self.assertIn(PLAN["nartak"]["r2"], text)
        b.write_game(SPEC_GAME, view_ctx(), 1, 9)
        self.assertIn("  r2: " + PLAN["nartak"]["r2"], b.text().split("\n"))


class TestSplitPlanSteps(unittest.TestCase):
    """R1: with a seed, role: and r1: to r4: after `plan game` are fields of that step; the game answer after them goes
    to the game. Without one, the split is what it was."""

    ACT = ["plan game", "win: claims on husk_2 and husk_4, 40 by R6", "r2: kill Citadel Crossbowman in R2", "1"]

    def test_with_a_seed_the_round_fields_join_the_plan_step(self):
        pre, rest = G.split_plan_steps(self.ACT, seed=True)
        self.assertEqual(
            pre, ["plan game\nwin: claims on husk_2 and husk_4, 40 by R6\nr2: kill Citadel Crossbowman in R2"]
        )
        self.assertEqual(rest, ["1"])
        pre, rest = G.split_plan_steps(["plan game", "- role: make them come", "r4: hold husk_2 to R6", "2"], seed=True)
        self.assertEqual((pre, rest), (["plan game\n- role: make them come\nr4: hold husk_2 to R6"], ["2"]))
        b = book()
        ok, reply = b.apply(pre[0], view_ctx(), 1, 9, in_act=True)
        self.assertTrue(ok, reply)
        self.assertEqual((b.game.fields["role"], b.game.fields["r4"]), ("make them come", "hold husk_2 to R6"))

    def test_the_act_stores_r2(self):
        b = book()
        pre, rest = G.split_plan_steps(self.ACT, seed=b.seed is not None)
        for s in pre:
            ok, reply = b.apply(s, view_ctx(), 1, 9, in_act=True)
            self.assertTrue(ok, reply)
        self.assertEqual(b.game.fields["r2"], "kill Citadel Crossbowman in R2")
        self.assertEqual(rest, ["1"])

    def test_a_setup_step_is_unchanged(self):
        steps = ["plan setup", "corner: either", "r1: Cabra Mauler to husk_2", "role: press", "1"]
        self.assertEqual(G.split_plan_steps(steps, seed=True), G.split_plan_steps(steps))
        self.assertEqual(G.split_plan_steps(steps)[1], ["role: press", "1"])

    def test_without_a_seed_the_split_is_what_it_was(self):
        self.assertEqual(
            G.split_plan_steps(self.ACT),
            (["plan game\nwin: claims on husk_2 and husk_4, 40 by R6"], ["r2: kill Citadel Crossbowman in R2", "1"]),
        )
        self.assertEqual(G.split_plan_steps(self.ACT, seed=False), G.split_plan_steps(self.ACT))


# ------------------------------------------------------------------------------------------------- combos
class TestCommunityCombos(unittest.TestCase):
    def test_no_data_the_sheet_as_it_was(self):
        for key in KEYS:
            self.assertEqual(CB.sheet_with_community(key, deck_of(key), None), (CB.sheet(key), []), key)

    def test_the_base_sheet_is_the_unchanged_prefix(self):
        for key in KEYS:
            text, ids = CB.sheet_with_community(key, deck_of(key), COMBOS)
            base = CB.sheet(key)
            if key not in COMBOS:
                self.assertEqual((text, ids), (base, []), key)
            else:
                self.assertTrue(text.startswith(base + "\n"), key)
                self.assertIn(CB.COMMUNITY_HEAD, text, key)
                self.assertTrue(ids, key)

    def test_a_play_shows_only_with_its_cards_in_the_deck(self):
        deck = deck_of("thundersteps")
        text, ids = CB.community_block("thundersteps", deck, COMBOS)
        self.assertIn("Knock it into Noxious Fleshgardens", text)
        self.assertEqual(ids, ["P-thundersteps-13", "P-thundersteps-20", "P-thundersteps-22"])
        deck.pop("Boneclaw Raider")
        text, ids = CB.community_block("thundersteps", deck, COMBOS)
        self.assertNotIn("Fleshgardens for 3", text)
        self.assertEqual(ids, ["P-thundersteps-13", "P-thundersteps-22"])
        self.assertIn("C2. Berserk on your terms", text)
        # a play naming only its own Seeker in brackets needs no deck card
        self.assertIn(" Hold: The guide uses it at a moment the opponent does not expect, not as a habit.", text)

    def test_every_card_of_a_play_is_needed(self):
        deck = deck_of("morrida")
        self.assertIn("P-morrida-13", CB.community_block("morrida", deck, COMBOS)[1])
        for card in ("Deadeye Archer", "Disembody"):
            d = dict(deck)
            d[card] = 0
            self.assertNotIn("P-morrida-13", CB.community_block("morrida", d, COMBOS)[1], card)

    def test_a_watch_line_needs_the_deck_cards_it_brackets(self):
        deck = deck_of("morrida")
        text, ids = CB.community_block("morrida", deck, COMBOS)
        self.assertIn("Watch: Necromancy target: an Umberland Shade (SPD 8, Flying)", text)
        self.assertEqual(ids, ["P-morrida-13", "P-morrida-7"])
        deck.pop("Stitched Corpse")
        text, ids = CB.community_block("morrida", deck, COMBOS)
        self.assertNotIn("Watch:", text)
        self.assertEqual(ids, ["P-morrida-13"])

    def test_a_watch_line_needs_no_seeker_card_nor_a_relic(self):
        data = copy.deepcopy(COMBOS)
        data["morrida"]["watch"] = ["[Countess Morrida Umberland] raises it; [Everlasting Heart] returns it to hand."]
        text, ids = CB.community_block("morrida", deck_of("morrida"), data)
        self.assertIn("Watch: Countess Morrida Umberland raises it", text)
        self.assertIn("P-morrida-7", ids)

    def test_the_block_renders_a_play_whole(self):
        p = COMBOS["morrida"]["plays"][0]
        text, _ = CB.community_block("morrida", deck_of("morrida"), COMBOS)
        lines = text.split("\n")
        self.assertEqual(lines[0], CB.COMMUNITY_HEAD)
        self.assertEqual(lines[1], "C1. " + p["name"])
        self.assertEqual(lines[2], " Do: " + p["how"].replace("[", "").replace("]", ""))
        self.assertEqual(lines[3], " Needs: " + p["needs"])
        self.assertEqual(lines[4], " Fails: " + p["fails"].replace("[", "").replace("]", ""))

    def test_no_size_squeeze(self):
        # the block has no cap of its own: a long play is shown whole, beyond the base sheet's MAX_CHARS
        data = copy.deepcopy(COMBOS)
        data["polinore"]["plays"][0]["how"] = "word " * 500
        text, _ = CB.sheet_with_community("polinore", deck_of("polinore"), data)
        self.assertIn(("word " * 500).strip(), text)
        self.assertGreater(len(text), CB.MAX_CHARS)

    def test_a_seeker_without_entries_or_an_unknown_deck(self):
        self.assertEqual(CB.community_block("sigrith", deck_of("sigrith"), COMBOS), (None, []))
        text, ids = CB.community_block("thundersteps", None, COMBOS)
        self.assertEqual(ids, ["P-thundersteps-13", "P-thundersteps-22"], "an unknown deck holds no gated card")

    def test_the_ids_are_the_plays_own_advice_ids(self):
        # R21: each shown play's `ids` and each shown watch line's `watch_ids`, in order; every box deck
        for key in KEYS:
            e = COMBOS.get(key)
            _t, ids = CB.community_block(key, deck_of(key), COMBOS)
            if not e:
                continue
            want = [i for p in e["plays"] if CB._holds(deck_of(key), p.get("cards") or []) for i in p["ids"]]
            self.assertEqual(ids[: len(want)], want, key)
            self.assertFalse([i for i in ids if i.startswith("C-")], key)
        data = copy.deepcopy(COMBOS)
        data["morrida"]["plays"][0]["ids"] = ["P-morrida-13", "S7"]
        data["morrida"]["watch"] = data["morrida"]["watch"] * 2
        data["morrida"]["watch_ids"] = [["P-morrida-7"], ["P-morrida-3", "P-morrida-4"]]
        self.assertEqual(
            CB.community_block("morrida", deck_of("morrida"), data)[1],
            ["P-morrida-13", "S7", "P-morrida-7", "P-morrida-3", "P-morrida-4"],
        )
        # a play carrying two ids is still one play: the next is numbered C2
        data["thundersteps"]["plays"][0]["ids"] = ["P-thundersteps-13", "P-thundersteps-14"]
        text, ids = CB.community_block("thundersteps", deck_of("thundersteps"), data)
        self.assertEqual(ids[:3], ["P-thundersteps-13", "P-thundersteps-14", "P-thundersteps-20"])
        self.assertIn("\nC2. Knock it into Noxious Fleshgardens\n", text)

    def test_a_play_without_ids_keeps_its_place_id(self):
        data = copy.deepcopy(COMBOS)
        del data["thundersteps"]["plays"][1]["ids"]
        del data["morrida"]["watch_ids"]
        self.assertEqual(
            CB.community_block("thundersteps", deck_of("thundersteps"), data)[1],
            ["P-thundersteps-13", "C-thundersteps-2", "P-thundersteps-22"],
        )
        self.assertEqual(
            CB.community_block("morrida", deck_of("morrida"), data)[1], ["P-morrida-13", "C-morrida-watch"]
        )


# ------------------------------------------------------------------------------------------------- matchups
class TestDeckTags(unittest.TestCase):
    def tags(self, key):
        return T.deck_tags(deck_of(key), extra_of(key))

    def test_swarm_and_ranged_by_count(self):
        self.assertEqual({k for k in KEYS if "swarm" in self.tags(k)}, {"vorendal", "morrida"})
        self.assertEqual(
            {k for k in KEYS if "ranged_units" in self.tags(k)}, {"sigrith", "vorendal", "polinore", "londriel"}
        )

    def test_the_count_thresholds(self):
        # Vorendal's 12 cheap unit copies: 10 is the line
        d = deck_of("vorendal")
        db = T._db()
        cheap = [n for n, c in d.items() if db[n]["card_type"] == "unit" and (db[n].get("echo_cost") or 99) <= 3]
        while sum(d[n] for n in cheap) > 10:
            n = next(x for x in cheap if d[x])
            d[n] -= 1
        self.assertIn("swarm", T.deck_tags(d))
        d[next(x for x in cheap if d[x])] -= 1
        self.assertNotIn("swarm", T.deck_tags(d))
        # a unit costing 4 is no cheap unit
        d[next(x for x in cheap if d[x])] -= 1
        d["Cabra Mauler"] = 3
        self.assertNotIn("swarm", T.deck_tags(d))
        # Sigrith's 6 units with RNG 6+: 6 is the line
        s = deck_of("sigrith")
        far = [n for n, c in s.items() if db[n]["card_type"] == "unit" and (db[n]["stats"].get("range") or 0) >= 6]
        self.assertEqual(sum(s[n] for n in far), 6)
        s[far[0]] -= 1
        self.assertNotIn("ranged_units", T.deck_tags(s))

    def test_push_pull_is_the_forced_class(self):
        got = {k for k in KEYS if "push_pull" in self.tags(k)}
        self.assertEqual(got, {"auric", "thundersteps", "ingor", "morrida", "polinore", "nartak"})
        self.assertNotIn("push_pull", T.deck_tags({}, []))
        self.assertIn("push_pull", T.deck_tags({}, ["Storm's Eye"]))

    def test_text_tags(self):
        self.assertIn("area_damage", self.tags("ingor"))
        self.assertIn("damage_absorb", self.tags("polinore"))
        self.assertNotIn("damage_absorb", self.tags("griza"))
        # decision 7: a discard the victim chooses does not count; Jinx (an open rules question) does not count yet
        self.assertIn("hand_discard", self.tags("jonru"))
        self.assertNotIn("hand_discard", self.tags("griza"))


def deck_answer(key: str) -> dict:
    return standard_answer(key, {"units": []})


class TestMatchups(unittest.TestCase):
    def trailer(self, own, enemy, **kw):
        return T.matchup_trailer(own, enemy, deck_of(enemy), MATCHUPS, own_list=deck_of(own), **kw)

    def ids(self, own, enemy):
        return self.trailer(own, enemy, enemy_extra=extra_of(enemy), own_extra=extra_of(own))[1]

    def test_named_and_keyed_entries(self):
        self.assertEqual(self.ids("nartak", "londriel"), ["M3", "M4", "M13"])  # her area damage into its Protection
        self.assertEqual(self.ids("nartak", "griza"), ["M5"])
        self.assertEqual(self.ids("polinore", "vorendal"), ["M2"])  # R39: M1 moved into Polinore's r3
        self.assertEqual(self.ids("polinore", "ingor"), ["M2-ingor"])
        self.assertEqual(self.ids("griza", "jonru"), ["M14"])
        self.assertEqual(self.ids("jonru", "jonru"), ["M9"])
        self.assertEqual(self.ids("sigrith", "auric"), [])

    def test_own_effects_too(self):
        # M13: own area damage and enemy Protection
        self.assertIn("M13", self.ids("ingor", "polinore"))
        self.assertNotIn("M13", self.ids("griza", "polinore"))
        self.assertNotIn("M13", self.ids("ingor", "griza"))

    def test_the_trailer_text(self):
        text, ids = self.trailer("nartak", "londriel")
        lines = text.split("\n")
        self.assertEqual(lines[0], T.MATCHUP_HEAD)
        by_id = {m["id"]: m["text"] for m in MATCHUPS}
        self.assertEqual(lines[1:], ["- " + by_id[i] for i in ids])

    def test_one_text_once(self):
        data = copy.deepcopy(MATCHUPS)
        data.append({**next(m for m in data if m["id"] == "M4"), "id": "M4b"})
        self.assertEqual(T.matchup_trailer("nartak", "londriel", deck_of("londriel"), data)[1], ["M3", "M4"])

    def test_an_unknown_enemy_list_shows_the_named_entries_only(self):
        self.assertEqual(T.matchup_trailer("nartak", "londriel", None, MATCHUPS)[1], ["M4"])
        self.assertEqual(T.matchup_trailer("polinore", "ingor", None, MATCHUPS)[1], ["M2-ingor"])

    def test_the_profile_is_the_unchanged_prefix(self):
        for key in ("h3p_s1_374", "h3p_s4_102"):
            x = REAL_STATES[key]
            base = T.profile_text(x["deck_enemy"], x["view"])
            text, ids = T.profile_with_matchups(
                x["deck_enemy"], x["view"], MATCHUPS, "ingor", "polinore", own_list=deck_of("ingor")
            )
            self.assertTrue(text.startswith(base + "\n" + T.MATCHUP_HEAD + "\n"), key)
            self.assertEqual(ids, ["M10", "M13"])
            self.assertEqual(T.profile_with_matchups(x["deck_enemy"], x["view"], None, "ingor", "polinore"), (base, []))
            # nothing for this pair: the profile alone
            self.assertEqual(
                T.profile_with_matchups(x["deck_enemy"], x["view"], MATCHUPS, "griza", "polinore"), (base, [])
            )

    def test_the_starting_list_is_read_from_the_printed_copies(self):
        x = REAL_STATES["h3p_s1_374"]
        lst = T.starting_list(x["deck_enemy"])
        self.assertEqual(lst["Twin Flames"], 3)
        self.assertEqual(lst["Akhenzan Shieldmage"], 2, "n, never left (0 here)")
        bad = copy.deepcopy(x["deck_enemy"])
        bad["standard"] = False
        self.assertIsNone(T.starting_list(bad))

    def test_a_trailer_never_follows_an_unreadable_profile(self):
        text, ids = T.profile_with_matchups({"error": "busy"}, {}, MATCHUPS, "nartak", "londriel")
        self.assertEqual((text, ids), (T.profile_text({"error": "busy"}, {}), []))


if __name__ == "__main__":
    unittest.main()
