"""Lessons know their decks, and consolidate (docs/dev/agent_game_plan.md, "Decks and consolidation"): each new note
records a short fingerprint of both decks of its game; `lessons` shows the notes of the same two Seekers in a fixed
order (same two decks first, then another or an unrecorded deck, each such line marked), within the same cap; a write
that leaves the matchup's notes over what `lessons` shows asks once for `lessons consolidate`, which replaces the notes
it showed and keeps the replaced ones in the file's archive.

    python -m unittest scripts.agent_bridge.tests.test_lessons_decks
"""

from __future__ import annotations

import datetime
import json
import os
import re
import sys
import threading
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import core as C  # noqa: E402
import game_plan as G  # noqa: E402
from test_game_plan import deck30, plan_core  # noqa: E402
from test_lessons import Base  # noqa: E402

GRIZA = G.deck_fingerprint(deck30("griza"))
POL = G.deck_fingerprint(deck30("polinore"))
AURIC = G.deck_fingerprint(deck30("auric"))
TODAY = datetime.date.today().isoformat()


RETIRED = "S298: the live shared lessons file is retired (notes mined offline, notes_view.py; test_s298_notes_wiring)"


def entry(text, date="2026-12-20", mine="griza", enemy="polinore", my_deck=None, enemy_deck=None, **kw):
    e = G.make_entry(text, mine, enemy, my_deck=my_deck, enemy_deck=enemy_deck, **kw)
    e["date"] = date
    return e


def old_entry(text, date="2026-12-01"):
    """An entry as files written before decks were recorded hold it: no deck fields at all."""
    return {
        "date": date,
        "my_seeker": "griza",
        "enemy_seeker": "polinore",
        "result": "win",
        "score": "40-30",
        "round": 6,
        "text": text,
        "source": "game",
    }


class TestFingerprint(unittest.TestCase):
    def test_shape_order_and_counts(self):
        fp = G.deck_fingerprint(deck30("griza"))
        self.assertEqual(set(fp), {"hash", "cards"})
        self.assertRegex(fp["hash"], r"^[0-9a-f]{10}$")
        self.assertEqual(fp["cards"], 30)
        rev = dict(reversed(list(deck30("griza").items())))
        self.assertEqual(G.deck_fingerprint(rev), fp, "order-independent")
        # the Seeker and the Legacy are left out (the standard list holds them, the game keeps them apart)
        self.assertEqual(G.deck_fingerprint(C.standard_deck("griza")), fp)
        one_off = dict(deck30("griza"))
        k = sorted(one_off)[0]
        one_off[k] += 1
        changed = G.deck_fingerprint(one_off)
        self.assertNotEqual(changed["hash"], fp["hash"], "a count changes the hash")
        self.assertEqual(changed["cards"], 31)
        swapped = dict(deck30("griza"))
        swapped.pop(k)
        swapped["Healing Light"] = deck30("griza")[k]
        self.assertNotEqual(G.deck_fingerprint(swapped)["hash"], fp["hash"], "a name changes the hash")
        self.assertNotEqual(GRIZA, POL)
        for none in (None, {}, {"Twin Flames": 0}):
            self.assertIsNone(G.deck_fingerprint(none))

    def test_a_new_entry_has_both_fields_and_nothing_else_new(self):
        e = G.make_entry("x", "griza", "polinore", my_deck=GRIZA, enemy_deck=POL)
        self.assertEqual(
            set(e),
            {
                "date",
                "my_seeker",
                "enemy_seeker",
                "result",
                "score",
                "round",
                "text",
                "source",
                "my_deck",
                "enemy_deck",
                "side",
                "opponent",
                "checked",
            },
        )
        self.assertEqual((e["side"], e["opponent"], e["checked"]), ("griza", None, None))
        self.assertEqual((e["my_deck"], e["enemy_deck"]), (GRIZA, POL))
        self.assertEqual(G.make_entry("x", "griza", "polinore")["my_deck"], None)


class TestGroups(Base):
    def write(self, *rows, archive=None):
        data = {"about": "x", "matchups": {"griza_vs_polinore": list(rows)}}
        if archive is not None:
            data["archive"] = archive
        self.file.write_text(json.dumps(data), encoding="utf-8")

    def test_an_old_file_without_decks_loads_and_shows(self):
        self.write(old_entry("old one", "2026-12-01"), old_entry("older", "2026-11-01"))
        text = G.lessons_text("griza", "polinore", None, GRIZA, POL)
        lines = text.split("\n")
        self.assertIn("0 with these two decks", lines[0])
        self.assertIn("2 with another or unrecorded deck", lines[0])
        self.assertEqual(lines[1], "- [your side, 2026-12-01, win 40-30, R6] (deck not recorded) old one")
        self.assertEqual(lines[2], "- [your side, 2026-11-01, win 40-30, R6] (deck not recorded) older")
        # and with no decks known now at all (the old call)
        self.assertIn("(deck not recorded) old one", G.lessons_text("griza", "polinore"))
        # a write keeps the old rows as they were
        self.assertIsNone(G.add_lesson(entry("new", my_deck=GRIZA, enemy_deck=POL)))
        rows = json.loads(self.file.read_text(encoding="utf-8"))["matchups"]["griza_vs_polinore"]
        self.assertEqual(rows[0], old_entry("old one", "2026-12-01"))

    def test_the_fixed_order_and_the_marks(self):
        self.write(
            entry("same old", "2026-11-01", my_deck=GRIZA, enemy_deck=POL),
            entry("other enemy deck", "2026-12-20", my_deck=GRIZA, enemy_deck=AURIC),
            old_entry("unrecorded", "2026-12-15"),
            entry("same new", "2026-12-10", my_deck=GRIZA, enemy_deck=POL),
            entry("other own deck", "2026-12-05", my_deck=AURIC, enemy_deck=POL),
            entry("half recorded", "2026-12-04", my_deck=GRIZA, enemy_deck=None),
        )
        text, info = G.lessons_view("griza", "polinore", None, GRIZA, POL)
        lines = text.split("\n")
        self.assertIn("2 with these two decks, then 4 with", lines[0])
        body = [re.sub(r"^- \[[^\]]*\] ", "", ln) for ln in lines[1:]]
        self.assertEqual(
            body,
            [
                "same new",
                "same old",
                G.MARK_OTHER + " other enemy deck",
                G.MARK_UNRECORDED + " unrecorded",
                G.MARK_OTHER + " other own deck",
                G.MARK_UNRECORDED + " half recorded",
            ],
        )
        self.assertEqual(G.MARK_OTHER, "(another deck: weigh it against the cards in play)")
        self.assertEqual(G.MARK_UNRECORDED, "(deck not recorded)")
        # indices into the matchup's stored list, by group, for the record
        self.assertEqual(
            {k: info[k] for k in ("same", "other", "left", "in_file")},
            {"same": [3, 0], "other": [1, 2, 4, 5], "left": 0, "in_file": 6},
        )
        # this game's deck not known: nothing is "the same decks"; a note that recorded both is marked so
        text2, info2 = G.lessons_view("griza", "polinore", None, GRIZA, None)
        self.assertEqual(info2["same"], [])
        self.assertIn(G.MARK_NOW_UNKNOWN + " same new", text2)
        self.assertIn(G.MARK_OTHER + " other own deck", text2, "a side known on both and different: another deck")

    def test_the_cap_with_both_groups(self):
        rows = []
        for i in range(6):
            rows.append(entry(f"same {i} " + "s" * 400, f"2026-11-{i + 1:02d}", my_deck=GRIZA, enemy_deck=POL))
        for i in range(6):
            rows.append(entry(f"other {i} " + "o" * 400, f"2026-12-{i + 1:02d}", my_deck=AURIC, enemy_deck=POL))
        self.write(*rows)
        text, info = G.lessons_view("griza", "polinore", None, GRIZA, POL)
        self.assertLessEqual(len(text), G.LESSONS_SHOWN_CAP)
        lines = text.split("\n")
        shown = [ln for ln in lines[1:] if ln.startswith("- [")]
        self.assertEqual(len(shown), len(info["same"]) + len(info["other"]))
        # every same-deck note before any other, though all of them are older
        self.assertEqual(info["same"], [5, 4, 3, 2, 1])
        self.assertEqual(info["other"], [])
        self.assertIn("5 with these two decks, then 0 with", lines[0])
        self.assertEqual(info["left"], 7)
        self.assertTrue(lines[-1].startswith("(+7 lessons not shown"), lines[-1])
        # fewer same notes: the others follow, newest first, and stop at the first that does not fit
        self.write(*rows[4:])
        text, info = G.lessons_view("griza", "polinore", None, GRIZA, POL)
        self.assertLessEqual(len(text), G.LESSONS_SHOWN_CAP)
        self.assertEqual(info["same"], [1, 0])
        # (2026-12-24: each line now says whose side wrote it, so one fewer fits)
        self.assertEqual(info["other"], [7, 6])
        self.assertIn("2 with these two decks, then 2 with", text.split("\n")[0])
        for n in range(1, 25):
            mixed = [
                entry(f"e{i} " + "z" * (i * 53 % 590), f"2026-12-{i % 28 + 1:02d}", my_deck=(GRIZA, AURIC)[i % 2])
                for i in range(n)
            ]
            self.write(*mixed)
            self.assertLessEqual(len(G.lessons_text("griza", "polinore", None, GRIZA, None)), G.LESSONS_SHOWN_CAP, n)

    def test_another_seeker_pair_is_never_shown_and_the_other_side_is(self):
        data = {
            "matchups": {
                "griza_vs_auric": [entry("vs auric, same decks", enemy="auric", my_deck=GRIZA, enemy_deck=POL)],
                "polinore_vs_griza": [entry("mirror side", mine="polinore", enemy="griza", my_deck=GRIZA)],
                "griza_vs_polinore": [entry("this one", my_deck=GRIZA, enemy_deck=POL)],
            }
        }
        self.file.write_text(json.dumps(data), encoding="utf-8")
        text, info = G.lessons_view("griza", "polinore", None, GRIZA, POL)
        self.assertIn("this one", text)
        self.assertNotIn("auric", text)
        # (2026-12-24) the other side's notes of this matchup are shown, marked as theirs
        self.assertIn("[polinore side, 2026-12-20] " + G.MARK_OTHER + " mirror side", text)
        self.assertEqual(info["in_file"], 2)

    def test_the_archive_is_never_shown(self):
        self.write(entry("live", my_deck=GRIZA, enemy_deck=POL), archive=[{**entry("archived one"), "archived": TODAY}])
        text = G.lessons_text("griza", "polinore", None, GRIZA, POL)
        self.assertIn("live", text)
        self.assertNotIn("archived one", text)
        self.assertIsNone(G.add_lesson(entry("next")))
        self.assertEqual(len(json.loads(self.file.read_text(encoding="utf-8"))["archive"]), 1, "a write keeps it")

    def test_an_archive_of_another_shape_is_never_overwritten(self):
        raw = json.dumps({"matchups": {}, "archive": "text"})
        self.file.write_text(raw, encoding="utf-8")
        self.assertIn("cannot be read as lessons", G.add_lesson(entry("x")))
        self.assertIn(
            "cannot be read as lessons", G.consolidate_lessons("griza", "polinore", ["a [1]"], [entry("x")], None)
        )
        self.assertEqual(self.file.read_text(encoding="utf-8"), raw)


class TestConsolidateStore(Base):
    def rows(self):
        return json.loads(self.file.read_text(encoding="utf-8"))

    def test_replaces_archives_and_keeps_a_note_added_since(self):
        a = entry("a", "2026-12-01", my_deck=GRIZA, enemy_deck=POL)
        b = entry("b", "2026-12-02", my_deck=GRIZA, enemy_deck=AURIC)
        other = entry("someone else's", enemy="auric")
        for e in (a, b, other):
            G.add_lesson(e)
        shown = [a, b]
        late = entry("added by another connector", "2026-12-22")
        G.add_lesson(late)
        why = G.consolidate_lessons("griza", "polinore", ["first point [1]", "second point [1,2]"], shown, None)
        self.assertIsNone(why)
        data = self.rows()
        live = data["matchups"]["griza~polinore"]
        self.assertIn(late, live, "a note the agent was not shown is kept")
        new = [e for e in live if e.get("source") == "consolidated"]
        self.assertEqual(sorted(e["text"] for e in new), ["first point", "second point"])
        for e in new:
            self.assertEqual(e["date"], TODAY)
            self.assertEqual(e["my_deck"], GRIZA, "every merged note had the same own deck: kept")
            self.assertIsNone(e["enemy_deck"], "the enemy decks differed: not recorded")
            self.assertEqual((e["result"], e["score"], e["round"]), (None, None, None))
        self.assertEqual(data["matchups"]["auric~griza"], [other], "another matchup untouched")
        arch = data["archive"]
        self.assertEqual([{k: v for k, v in r.items() if k not in ("archived", "matchup")} for r in arch], [a, b])
        self.assertTrue(all(r["archived"] == TODAY and r["matchup"] == "griza~polinore" for r in arch))
        # shown in the agent's order (the first line first) right after the newest
        body = [
            re.sub(r"^- \[[^\]]*\] (\([^)]*\) )?", "", ln) for ln in G.lessons_text("griza", "polinore").split("\n")
        ]
        self.assertEqual(body[1:3], ["first point", "second point"])
        # a second consolidation appends to the archive, never replaces it
        live = self.rows()["matchups"]["griza~polinore"]
        self.assertIsNone(G.consolidate_lessons("griza", "polinore", ["merged [1,2,3]"], live, None))
        data = self.rows()
        self.assertEqual(len(data["archive"]), 5)
        self.assertEqual([e["text"] for e in data["matchups"]["griza~polinore"]], ["merged"])

    def test_all_same_decks_are_kept(self):
        a = entry("a", my_deck=GRIZA, enemy_deck=POL)
        b = entry("b", "2026-12-21", my_deck=GRIZA, enemy_deck=POL)
        G.add_lesson(a)
        G.add_lesson(b)
        self.assertIsNone(G.consolidate_lessons("griza", "polinore", ["x [1,2]"], [a, b], None))
        e = self.rows()["matchups"]["griza~polinore"][0]
        self.assertEqual((e["my_deck"], e["enemy_deck"]), (GRIZA, POL))
        c = old_entry("unrecorded")
        G.add_lesson(c)
        live = self.rows()["matchups"]["griza~polinore"]
        self.assertIsNone(G.consolidate_lessons("griza", "polinore", ["y [1,2]"], live, None))
        e = self.rows()["matchups"]["griza~polinore"][0]
        self.assertEqual((e["my_deck"], e["enemy_deck"]), (None, None), "one note without decks: none kept")

    def test_notes_changed_since_they_were_shown(self):
        a = entry("a")
        G.add_lesson(a)
        self.assertIsNone(G.consolidate_lessons("griza", "polinore", ["x [1]"], [a], None))
        before = self.file.read_text(encoding="utf-8")
        why = G.consolidate_lessons("griza", "polinore", ["y [1]"], [a], None)
        self.assertIn("changed since", why)
        self.assertEqual(self.file.read_text(encoding="utf-8"), before)

    def test_busy_and_never_stored_unless_read_back(self):
        a = entry("a")
        G.add_lesson(a)
        lock = self.file.with_name(self.file.name + ".lock")
        lock.write_text("1", encoding="utf-8")
        try:
            with mock.patch.object(G, "LOCK_WAIT_S", 0.2):
                self.assertIn("busy", G.consolidate_lessons("griza", "polinore", ["x [1]"], [a], None))
        finally:
            lock.unlink()
        with mock.patch.object(G.os, "replace", lambda s, d: None):
            self.assertIn("did not keep", G.consolidate_lessons("griza", "polinore", ["x [1]"], [a], None))
        self.assertEqual(self.rows()["matchups"]["griza~polinore"], [a])

    def test_two_connectors_consolidating_at_once(self):
        rows = [entry(f"n{i}", f"2026-12-{i + 1:02d}") for i in range(5)]
        for e in rows:
            G.add_lesson(e)
        said = []
        go = threading.Barrier(2)

        def seat(name):
            go.wait()
            said.append(G.consolidate_lessons("griza", "polinore", [f"by {name} [1,2,3,4,5]"], rows, None))

        ts = [threading.Thread(target=seat, args=(n,)) for n in ("red", "blue")]
        for t in ts:
            t.start()
        for t in ts:
            t.join(60)
        self.assertEqual(sum(1 for w in said if w is None), 1, said)
        self.assertEqual(sum(1 for w in said if w and "changed since" in w), 1, said)
        data = self.rows()
        self.assertEqual(len(data["matchups"]["griza~polinore"]), 1)
        self.assertEqual(len(data["archive"]), 5, "each replaced note archived once")


class TestCoreDecks(Base):
    def setUp(self):
        super().setUp()
        os.environ["AGENT_BRIDGE_LESSONS"] = "1"
        self.trail = []

    def core(self):
        c = plan_core()
        c.trail = lambda kind, a, reply: self.trail.append((kind, a))
        return c

    def over(self, c):
        c.adapter.queue = [{"status": "over", "winner": "player2", "reason": "mastery", "round": 7, "mastery": {}}]
        return c.wait_for_turn(1.0)

    def rows(self):
        return json.loads(self.file.read_text(encoding="utf-8"))["matchups"]["griza~polinore"]

    def events(self, ev):
        return [a for k, a in self.trail if k == "lessons" and a["event"] == ev]

    def fill(self, n=6, size=480):
        for i in range(n):
            G.add_lesson(entry(f"older note {i} " + "w" * size, f"2026-12-{i + 1:02d}"))

    @unittest.skip(RETIRED)
    def test_a_write_records_both_decks(self):
        c = self.core()
        c.wait_for_turn(1.0)
        self.over(c)
        self.assertIn("stored", c.lessons_cmd("write Their pushes decided it."))
        e = self.rows()[0]
        self.assertEqual(e["my_deck"], GRIZA, "the seat's own starting list")
        self.assertEqual(e["enemy_deck"], POL, "the enemy's public starting list")
        w = self.events("write")[-1]
        self.assertEqual((w["my_deck"], w["enemy_deck"], w["asked"]), (GRIZA, POL, False))

    @unittest.skip(RETIRED)
    def test_an_enemy_list_not_known_is_not_recorded(self):
        c = plan_core(deck_enemy={"piles": True, "standard": False, "why": "an imported deck"})
        c.wait_for_turn(1.0)
        self.over(c)
        self.assertIn("stored", c.lessons_cmd("write Imported deck game."))
        e = self.rows()[0]
        self.assertEqual((e["my_deck"], e["enemy_deck"]), (GRIZA, None))

    @unittest.skip(RETIRED)
    def test_an_own_list_never_read_is_not_recorded(self):
        # a connector that never read the seat's own list falls back to the Seeker's standard list for the material:
        # a guess, so the note records no own deck
        c = plan_core(own=False)
        c.wait_for_turn(1.0)
        self.assertIsNone(c.plan_own)
        self.assertIn("standard griza list", c._plan_lists()["own_note"])
        self.over(c)
        self.assertIn("stored", c.lessons_cmd("write Their pushes decided it."))
        e = self.rows()[0]
        self.assertEqual((e["my_deck"], e["enemy_deck"]), (None, POL))

    @unittest.skip(RETIRED)
    def test_the_read_is_recorded_with_what_was_shown(self):
        G.add_lesson(entry("same", my_deck=GRIZA, enemy_deck=POL))
        G.add_lesson(old_entry("old"))
        c = self.core()
        c.wait_for_turn(1.0)
        out = c.lessons_cmd("")
        self.assertIn("1 with these two decks, then 1 with", out)
        r = self.events("read")[-1]
        self.assertEqual(
            {k: r[k] for k in ("same", "other", "left", "in_file", "my_deck", "enemy_deck")},
            {"same": [0], "other": [1], "left": 0, "in_file": 2, "my_deck": GRIZA, "enemy_deck": POL},
        )

    @unittest.skip(RETIRED)
    def test_the_ask_comes_once_with_every_stored_note(self):
        self.fill()
        G.add_lesson(entry("vs auric", enemy="auric"))
        c = self.core()
        c.wait_for_turn(1.0)
        self.over(c)
        out = c.lessons_cmd("write This game: their swaps decided it.")
        self.assertIn("stored for griza vs polinore", out)
        self.assertIn(G.CONSOLIDATE_ASK_HEAD, out)
        self.assertIn(f"at most {G.CONSOLIDATE_MAX} notes", out)
        for i in range(6):
            self.assertIn(f"older note {i} ", out)
        self.assertIn("This game: their swaps decided it.", out)
        self.assertNotIn("vs auric", out)
        w = self.events("write")[-1]
        self.assertEqual((w["asked"], w["ask_notes"]), (True, 7))
        again = c.lessons_cmd("write This game, rewritten.")
        self.assertIn("replaces this game's earlier entry", again)
        self.assertNotIn(G.CONSOLIDATE_ASK_HEAD, again, "asked once a game")
        self.assertFalse(self.events("write")[-1]["asked"])
        # the second write's entry took the first's place among the notes to consolidate
        self.assertIn("This game, rewritten.", [e["text"] for e in c.lessons_ask_rows])
        self.assertNotIn("This game: their swaps decided it.", [e["text"] for e in c.lessons_ask_rows])

    @unittest.skip(RETIRED)
    def test_no_ask_while_everything_fits(self):
        self.fill(2, 100)
        c = self.core()
        c.wait_for_turn(1.0)
        self.over(c)
        out = c.lessons_cmd("write Fits.")
        self.assertNotIn(G.CONSOLIDATE_ASK_HEAD, out)
        self.assertIn("REFUSED: only when a `lessons write` reply asks", c.lessons_cmd("consolidate One merged note."))
        self.assertEqual(self.events("consolidate")[-1]["why"], "not asked")
        self.assertEqual(len(self.rows()), 3)

    def asked_core(self):
        self.fill()
        c = self.core()
        c.wait_for_turn(1.0)
        self.over(c)
        self.assertIn(G.CONSOLIDATE_ASK_HEAD, c.lessons_cmd("write This game: their swaps decided it."))
        return c

    @unittest.skip(RETIRED)
    def test_consolidate_accepted(self):
        c = self.asked_core()
        G.add_lesson(entry("written meanwhile by another seat", "2026-12-23"))
        text = (
            "Their swaps pull a carrier off its husk. [1,2]\nTwin Flames finishes a wounded carrier. [3]\n- Keep two "
            "near. [4,5,6,7]"
        )
        out = c.lessons_cmd("consolidate " + text)
        self.assertIn("consolidated", out)
        self.assertIn("7 notes archived", out)
        data = json.loads(self.file.read_text(encoding="utf-8"))
        live = data["matchups"]["griza~polinore"]
        self.assertEqual(
            sorted(e["text"] for e in live if e["source"] == "consolidated"),
            sorted(
                [
                    "Their swaps pull a carrier off its husk.",
                    "Twin Flames finishes a wounded carrier.",
                    "Keep two near.",
                ]
            ),
        )
        self.assertIn("written meanwhile by another seat", [e["text"] for e in live])
        self.assertEqual(len(data["archive"]), 7)
        r = self.events("consolidate")[-1]
        self.assertTrue(r["stored"])
        self.assertEqual(r["notes"], 3)
        self.assertEqual(len(r["replaced"]), 7)
        self.assertIn("This game: their swaps decided it.", [x["text"] for x in r["replaced"]])
        self.assertLessEqual(len(G.lessons_text("griza", "polinore", None, GRIZA, POL)), G.LESSONS_SHOWN_CAP)
        self.assertEqual(G.lessons_view("griza", "polinore", None, GRIZA, POL)[1]["left"], 0)
        # once per game
        again = c.lessons_cmd("consolidate Another merge. [1]")
        self.assertIn("once a game", again)
        self.assertFalse(self.events("consolidate")[-1]["stored"])
        self.assertEqual(c.summary()["lessons"]["consolidated"], 1)

    @unittest.skip(RETIRED)
    def test_consolidate_refusals_leave_the_file_as_it_is(self):
        c = self.asked_core()
        before = self.file.read_text(encoding="utf-8")
        seven = "\n".join(f"point {i} [1]" for i in range(G.CONSOLIDATE_MAX + 1))
        too_wide = "\n".join("n" * 590 + " [1]" for _ in range(5))
        for text, why in (
            ("", "no text"),
            (seven, f"at most {G.CONSOLIDATE_MAX}"),
            ("x" * (G.LESSON_CAP + 1), "over the cap"),
            ("Seed 3 went badly. [1]", "seed"),
            ("game b4p_s5 showed it [1]", "seed"),
            ("M3 died early. [1]", "unit code"),
            ("Healing Light saved them. [1]", "Healing Light"),
            ("fine [1]\nM3 died early. [2]", "note 2"),
            ("no sources here", "numbers of the notes it comes from"),
            ("a fine note [99]", "a number the ask did not show"),
            (too_wide, "does not fit"),
        ):
            out = c.lessons_cmd("consolidate " + text)
            self.assertIn("REFUSED", out, text)
            self.assertIn(why, out, text)
            self.assertEqual(self.file.read_text(encoding="utf-8"), before, text)
            r = self.events("consolidate")[-1]
            self.assertFalse(r["stored"])
        self.assertIn("consolidated", c.lessons_cmd("consolidate Now a good one. [1]"), "refusals use up nothing")

    @unittest.skip(RETIRED)
    def test_consolidate_before_the_game_is_over(self):
        self.fill()
        c = self.core()
        c.wait_for_turn(1.0)
        before = self.file.read_text(encoding="utf-8")
        out = c.lessons_cmd("consolidate merged")
        self.assertIn("only once the game is over", out)
        self.assertEqual(self.file.read_text(encoding="utf-8"), before)
        self.assertEqual(self.events("consolidate")[-1]["why"], "not over")

    @unittest.skip(RETIRED)
    def test_the_notes_changed_by_another_connector(self):
        c = self.asked_core()
        live = self.rows()
        self.assertIsNone(G.consolidate_lessons("griza", "polinore", ["the other seat's merge [1]"], live, None))
        out = c.lessons_cmd("consolidate mine [1]")
        self.assertIn("changed since", out)
        self.assertEqual([e["text"] for e in self.rows()], ["the other seat's merge"])

    @unittest.skip(RETIRED)
    def test_a_new_game_asks_again(self):
        c = self.asked_core()
        self.assertIn("consolidated", c.lessons_cmd("consolidate merged [1]"))
        c._reset_plan_state()
        self.assertFalse(c.lessons_asked)
        self.assertFalse(c.lessons_consolidated)
        self.assertIsNone(c.lessons_ask_rows)
        for k in ("lessons_asked", "lessons_consolidated", "lessons_ask_rows"):
            self.assertIn(k, C.Core.PLAN_STATE, "a re-pairing in the same game carries it")


class TestImportAndDocs(Base):
    def test_imported_notes_have_no_deck(self):
        src = Path(self.tmp.name) / "n.txt"
        src.write_text("Their swaps decided it.\n", encoding="utf-8")
        G.import_lessons(src, "griza", "polinore")
        e = json.loads(self.file.read_text(encoding="utf-8"))["matchups"]["griza~polinore"][0]
        self.assertEqual((e["my_deck"], e["enemy_deck"], e["source"]), (None, None, "import"))
        self.assertIn(G.MARK_UNRECORDED, G.lessons_text("griza", "polinore", None, GRIZA, POL))

    @unittest.skip(RETIRED)
    def test_the_help_and_the_tool_name_consolidate(self):
        import mcp_server

        self.assertIn("lessons consolidate", G.help_text(False, True))
        self.assertIn("consolidate", mcp_server.LESSONS_TOOL["description"])
        os.environ["AGENT_BRIDGE_LESSONS"] = "1"
        self.assertIn(
            "`lessons consolidate <text>`", C.Core(type("A", (), {"query": lambda s, op, **k: {}})()).lessons_cmd("x")
        )


def fit_notes(mark: str, n: int = G.CONSOLIDATE_MAX, extra: int = 0) -> list:
    """n notes that fill LESSONS_SHOWN_CAP exactly as `lessons` shows them from the writer's side, each line carrying
    `mark` (plus `extra` characters over)."""
    head = len(G._lessons_head("griza", "polinore", 0, n, n, 0))
    fixed = len(f"- [your side, {TODAY}] {mark} ") + 1
    budget = G.LESSONS_SHOWN_CAP - head - n * fixed + extra
    sizes = [budget // n] * n
    sizes[0] += budget - sum(sizes)
    return [f"n{i} " + "a" * (sz - 3) for i, sz in enumerate(sizes)]


def widest_consolidation(n: int = G.CONSOLIDATE_MAX) -> list:
    """The longest n same-size notes (each with its sources "[1]") check_consolidated still takes."""

    def notes(k):
        return [f"n{i} " + "a" * k + " [1]" for i in range(n)]

    lo, hi = 1, G.LESSON_CAP
    while lo < hi:
        mid = (lo + hi + 1) // 2
        if G.check_consolidated(notes(mid), None, "griza", "polinore") is None:
            lo = mid
        else:
            hi = mid - 1
    return notes(lo)


LONGEST = max((G.MARK_OTHER, G.MARK_UNRECORDED, G.MARK_NOW_UNKNOWN), key=len)
SHORTEST = min((G.MARK_OTHER, G.MARK_UNRECORDED, G.MARK_NOW_UNKNOWN), key=len)


class TestFixRoundStore(Base):
    """The independent review's findings on the store side (rev284: S1, S2, S3, S6, N1, N2, N4, N5)."""

    def data(self):
        return json.loads(self.file.read_text(encoding="utf-8"))

    def test_s1_six_notes_that_pass_the_check_always_show_whole(self):
        notes = widest_consolidation()
        self.assertEqual(len(notes), 6)
        self.assertIsNone(G.check_consolidated(notes, None, "griza", "polinore"))
        a = entry("a", my_deck=GRIZA, enemy_deck=POL)
        G.add_lesson(a)
        self.assertIsNone(G.consolidate_lessons("griza", "polinore", notes, [a], None))
        # shown from either side, whatever this game's decks, live or not
        for mine, enemy in (("griza", "polinore"), ("polinore", "griza")):
            for now in ((None, POL), (GRIZA, POL), (None, None), (AURIC, POL), (POL, GRIZA)):
                for live in (False, True):
                    text, info = G.lessons_view(mine, enemy, None, *now, live=live)
                    self.assertEqual(info["left"], 0, (mine, now))
                    self.assertEqual(len(info["same"]) + len(info["other"]), 6, (mine, now))
                    self.assertLessEqual(len(text), G.LESSONS_SHOWN_CAP, (mine, now))
        # one character more: refused
        wider = [n.replace(" [1]", "a [1]") for n in notes]
        self.assertIn("does not fit", G.check_consolidated(wider, None, "griza", "polinore"))

    def test_s1_no_footer_room_held_when_everything_fits(self):
        rows = [entry(t, TODAY) for t in fit_notes(G.MARK_UNRECORDED)]
        text, info = G.render_lessons("griza", "polinore", rows, GRIZA, POL)
        self.assertEqual(info["left"], 0)
        self.assertEqual(len(text), G.LESSONS_SHOWN_CAP, "exactly the cap, no footer")

    def test_s6_exactly_six_accepted_and_seven_refused(self):
        six = [f"point {i} [1]" for i in range(6)]
        self.assertIsNone(G.check_consolidated(six, None, "griza", "polinore"))
        self.assertIn("at most 6", G.check_consolidated([*six, "point 6 [1]"], None, "griza", "polinore"))

    def test_s2_import_never_re_adds_an_archived_note(self):
        src = Path(self.tmp.name) / "n.txt"
        src.write_text("Their swaps decided it.\n\nKeep two near the husk.\n", encoding="utf-8")
        G.import_lessons(src, "griza", "polinore")
        live = self.data()["matchups"]["griza~polinore"]
        self.assertIsNone(G.consolidate_lessons("griza", "polinore", ["merged [1,2]"], live, None))
        rows = G.import_lessons(src, "griza", "polinore")
        self.assertEqual([w for _, w in rows], [G.ALREADY_STORED, G.ALREADY_STORED])
        self.assertEqual([e["text"] for e in self.data()["matchups"]["griza~polinore"]], ["merged"])
        # another matchup's archive does not count
        rows = G.import_lessons(src, "griza", "auric")
        self.assertEqual([w for _, w in rows], [None, None])

    def test_s3_the_footer_never_says_older(self):
        rows = [
            entry("same %d " % i + "s" * 500, f"2026-11-{i + 1:02d}", my_deck=GRIZA, enemy_deck=POL) for i in range(4)
        ]
        rows.append(entry("NEWEST other deck " + "o" * 300, "2026-12-22", my_deck=AURIC, enemy_deck=POL))
        text, info = G.render_lessons("griza", "polinore", rows, GRIZA, POL)
        self.assertNotIn("NEWEST", text)
        self.assertEqual(text.split("\n")[-1], "(+1 lesson not shown: the cap is 2,500 characters)")
        self.assertNotIn("older", text.split("\n")[-1])
        self.assertIn("the last in this order are left out", G.ask_text("griza", "polinore", rows, GRIZA, POL)[0])

    def test_s6_the_head_line_count_from_9_to_10(self):
        # eleven notes; the tenth fits only if the head is counted with 9 notes, not 10: it must be left out
        base = [entry(f"n{i:02d} " + "b" * 150, f"2026-12-{20 - i:02d}") for i in range(11)]
        lines = [G._entry_line(e, G.MARK_UNRECORDED, "griza") for e in base]
        reserve = len(G._lessons_footer(11)) + 1
        used = len(G._lessons_head("griza", "polinore", 0, 10, 10, 0)) + sum(1 + len(ln) for ln in lines[:10]) + reserve
        grow = G.LESSONS_SHOWN_CAP - used + 1  # one character over with the 10-note head
        base[9]["text"] += "c" * grow
        text, info = G.render_lessons("griza", "polinore", base, GRIZA, POL)
        self.assertEqual(len(info["other"]), 9, text.split("\n")[0])
        self.assertEqual(info["left"], 2)
        base[9]["text"] = base[9]["text"][:-1]
        self.assertEqual(len(G.render_lessons("griza", "polinore", base, GRIZA, POL)[1]["other"]), 10)

    def test_s6_a_fingerprint_needs_an_int_card_count(self):
        bad = entry("bad count", my_deck={"hash": GRIZA["hash"], "cards": "30"}, enemy_deck=POL)
        bad["my_deck"] = {"hash": GRIZA["hash"], "cards": "30"}
        self.assertEqual(G.deck_group(bad, GRIZA, POL), (2, G.MARK_UNRECORDED))
        good = entry("good", my_deck=GRIZA, enemy_deck=POL)
        self.assertEqual(G.deck_group(good, GRIZA, POL), (1, None))

    def test_n4_a_count_that_is_not_an_int_refuses_the_list(self):
        self.assertIsNotNone(G.deck_fingerprint({"Twin Flames": 3, "Somber Surrender": 2}))
        for bad in (True, 3.0, "3", None):
            self.assertIsNone(G.deck_fingerprint({"Twin Flames": 3, "Somber Surrender": bad}), bad)

    def test_s6_the_archive_is_read_back(self):
        a = entry("a")
        G.add_lesson(a)
        real = G._write_back

        def drop_archive(p, data):
            real(p, {k: v for k, v in data.items() if k != "archive"})

        with mock.patch.object(G, "_write_back", drop_archive):
            self.assertIn("did not keep", G.consolidate_lessons("griza", "polinore", ["x [1]"], [a], None))

    def test_n1_an_archive_of_non_objects_is_never_overwritten(self):
        raw = json.dumps({"matchups": {}, "archive": ["junk", 3]})
        self.file.write_text(raw, encoding="utf-8")
        self.assertIn("cannot be read as lessons", G.add_lesson(entry("x")))
        self.assertEqual(self.file.read_text(encoding="utf-8"), raw)

    def test_n2_one_identical_copy_replaced_per_shown_row(self):
        a = entry("same text")
        G.add_lesson(a)
        G.add_lesson(dict(a))
        self.assertIsNone(G.consolidate_lessons("griza", "polinore", ["merged [1]"], [a], None))
        d = self.data()
        self.assertEqual(sorted(e["text"] for e in d["matchups"]["griza~polinore"]), ["merged", "same text"])
        self.assertEqual(len(d["archive"]), 1)
        # both shown: both replaced; three shown when two are stored: changed
        self.file.unlink()
        G.add_lesson(a)
        G.add_lesson(dict(a))
        self.assertIn("changed since", G.consolidate_lessons("griza", "polinore", ["m [1]"], [a, a, a], None))
        self.assertIsNone(G.consolidate_lessons("griza", "polinore", ["m [1,2]"], [a, a], None))
        self.assertEqual(len(self.data()["archive"]), 2)

    def test_n5_one_long_line_is_told_one_note_per_line(self):
        why = G.check_consolidated(["x" * (G.LESSON_CAP + 1)], None, "griza", "polinore")
        self.assertIn("over the cap", why)
        self.assertIn("one note per line", why)

    def test_the_ask_covers_only_these_decks_and_unrecorded_notes(self):
        rows = [
            entry("same", "2026-12-10", my_deck=GRIZA, enemy_deck=POL),
            entry("half", "2026-12-09", my_deck=GRIZA, enemy_deck=None),
            old_entry("none", "2026-12-08"),
            entry("other enemy", "2026-12-11", my_deck=GRIZA, enemy_deck=AURIC),
            entry("other own, enemy unrecorded", "2026-12-12", my_deck=AURIC, enemy_deck=None),
        ]
        text, shown, left = G.ask_text("griza", "polinore", rows, GRIZA, POL)
        self.assertEqual([e["text"] for e in shown], ["same", "half", "none"])
        self.assertNotIn("other enemy", text)
        self.assertNotIn("other own", text)
        self.assertEqual(left, 0)
        # this game's enemy deck not known: no group 1; only notes with nothing recorded where this game knows nothing
        _, shown, _ = G.ask_text("griza", "polinore", rows, GRIZA, None)
        self.assertEqual([e["text"] for e in shown], ["half", "none"])
        _, shown, _ = G.ask_text("griza", "polinore", rows, None, None)
        self.assertEqual([e["text"] for e in shown], ["none"])

    def test_the_trigger_counts_only_the_notes_the_ask_would_cover(self):
        other = [
            entry(f"other {i} " + "o" * 550, f"2026-12-{i + 1:02d}", my_deck=AURIC, enemy_deck=POL) for i in range(8)
        ]
        self.assertFalse(
            G.ask_needed("griza", "polinore", other + [entry("mine", my_deck=GRIZA, enemy_deck=POL)], GRIZA, POL)
        )
        mine = [
            entry(f"mine {i} " + "m" * 550, f"2026-11-{i + 1:02d}", my_deck=GRIZA, enemy_deck=POL) for i in range(5)
        ]
        self.assertTrue(G.ask_needed("griza", "polinore", other + mine, GRIZA, POL))

    def test_the_ask_shows_at_most_fifteen_and_says_how_many_stay(self):
        rows = [
            entry(f"note {i:02d} " + "w" * 560, f"2026-12-{i + 1:02d}", result="conceded", score="40-40", rnd=10)
            for i in range(20)
        ]
        text, shown, left = G.ask_text("griza", "polinore", rows, GRIZA, POL)
        self.assertEqual(len(shown), G.ASK_SHOW_MAX)
        self.assertEqual(G.ASK_SHOW_MAX, 15)
        self.assertEqual(left, 5)
        self.assertEqual(shown[0]["text"].split()[1], "19", "the newest first")
        self.assertIn("5 older notes of these decks stay for a later consolidation", text)
        self.assertNotIn("note 04 ", text)
        self.assertLessEqual(len(text), G.ASK_MAX_CHARS)
        # a hand-edited file with notes far over the cap (one word, no space): each line cut, the text kept
        for r in rows:
            r["text"] = "y" * 3000
        big = G.ask_text("thundersteps", "thundersteps", rows, None, None)[0]
        self.assertLessEqual(len(big), G.ASK_MAX_CHARS)
        body = big.split("\n")[1:]
        self.assertEqual(len(body), 15)
        self.assertTrue(all(len(ln) == G.ASK_LINE_MAX and "yyyy" in ln for ln in body))


class TestFixRoundCore(TestCoreDecks):
    """The review's findings on the connector side (rev284: S4, S6, N6) and the ask's new scope."""

    def test_s4_a_list_read_after_a_card_left_is_not_fingerprinted(self):
        import copy

        from test_game_plan import setup_case

        _, v, _ = setup_case()
        v = copy.deepcopy(v)
        v["phase"] = "deploy"
        in_hand = {h["card"] if isinstance(h, dict) else h for h in v["me"].get("hand") or []}
        unit = next(
            k
            for k, n in deck30("griza").items()
            if G.db()[k].get("card_type") == "unit" and n >= 2 and k not in in_hand
        )
        v["units"] = [{"id": "M1", "mine": True, "card": unit, "seeker": False}]
        c = plan_core(view=v)
        c.adapter.query_reply["deck"]["cards"] = [
            dict(r, n=r["n"] - 1) if r["card"] == unit else r for r in c.adapter.query_reply["deck"]["cards"]
        ]
        c.wait_for_turn(1.0)
        self.assertEqual(sum(c.plan_own.values()), 29, "the material still reads the list")
        self.assertIsNone(c._lesson_decks()[0], "29 of 30: not the starting list")
        # deploy with nothing deployed yet: still the whole list
        v2 = copy.deepcopy(v)
        v2["units"] = []
        c2 = plan_core(view=v2)
        c2.wait_for_turn(1.0)
        self.assertEqual(c2._lesson_decks()[0], GRIZA)
        self.assertIn("plan_own_full", C.Core.PLAN_STATE)

    @unittest.skip(RETIRED)
    def test_s6_a_write_after_the_consolidation_is_refused(self):
        c = self.asked_core()
        self.assertIn("consolidated", c.lessons_cmd("consolidate merged one [1]"))
        rows = self.rows()
        out = c.lessons_cmd("write After merge.")
        self.assertIn("REFUSED", out)
        self.assertIn("consolidated", out)
        self.assertNotIn("replaces this game's earlier entry", out)
        self.assertEqual(self.rows(), rows)
        self.assertEqual(self.events("write")[-1]["why"], "consolidated")

    @unittest.skip(RETIRED)
    def test_another_deck_is_never_asked_or_replaced(self):
        G.add_lesson(entry("vs another deck", "2026-12-22", my_deck=GRIZA, enemy_deck=AURIC))
        c = self.asked_core()
        ask = [a for a in self.events("write") if a.get("asked")][-1]
        self.assertEqual(ask["ask_notes"], 7)
        self.assertIn("consolidated", c.lessons_cmd("consolidate merged [1]"))
        live = [e["text"] for e in self.rows()]
        self.assertIn("vs another deck", live)
        self.assertNotIn(
            "vs another deck", [e["text"] for e in json.loads(self.file.read_text(encoding="utf-8"))["archive"]]
        )

    @unittest.skip(RETIRED)
    def test_twenty_notes_fifteen_replaced_five_stay(self):
        self.fill(20, 300)
        c = self.core()
        c.wait_for_turn(1.0)
        self.over(c)
        out = c.lessons_cmd("write This game.")
        self.assertIn("6 older notes of these decks stay for a later consolidation", out)
        w = self.events("write")[-1]
        self.assertEqual((w["ask_notes"], w["ask_left"]), (15, 6))
        self.assertIn("consolidated", c.lessons_cmd("consolidate merged [1]"))
        self.assertEqual(len(self.rows()), 7)
        self.assertEqual(len(json.loads(self.file.read_text(encoding="utf-8"))["archive"]), 15)

    def test_n6_reads_query_the_game_once_and_never_before_the_first_decision(self):
        c = self.core()
        G.add_lesson(entry("x"))
        c.host_seekers = ("griza", "polinore")
        c.lessons_cmd("")
        self.assertEqual([q for q in c.adapter.queries if q == ("deck", {"name": "enemy"})], [])
        c.wait_for_turn(1.0)
        n0 = len(c.adapter.queries)
        for _ in range(3):
            c.lessons_cmd("")
        self.assertLessEqual(len([q for q in c.adapter.queries[n0:] if q == ("deck", {"name": "enemy"})]), 1)

    def test_n6_after_a_concede_with_no_list_read_nothing_is_asked_of_the_game(self):
        c = self.core()
        c.host_seekers = ("griza", "polinore")
        c.view_now = {"round": 2, "phase": "action", "me": {}, "opp": {}}
        c.ended = {"outcome": "conceded", "round": 2}

        def broken(op, **kw):
            raise RuntimeError("the game is gone")

        c.adapter.query = broken
        before = dict(c.trigger_failures)
        self.assertIn("LESSONS", c.lessons_cmd(""))
        self.assertEqual(c.trigger_failures, before)


if __name__ == "__main__":
    unittest.main()
