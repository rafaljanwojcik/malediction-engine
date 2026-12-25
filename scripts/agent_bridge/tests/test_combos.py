"""The `combos` lookup (docs/dev/agent_lookups_combos.md): a sheet per Seeker on how to play it, read from COMBOS.json.

python -m unittest scripts.agent_bridge.tests.test_combos
"""

from __future__ import annotations

import copy
import json
import re
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
ROOT = HERE.parents[1]
sys.path.insert(0, str(HERE))
import combos  # noqa: E402
import core  # noqa: E402

DB_NAMES = {c["name"] for c in json.loads((ROOT / "data" / "card_database.json").read_text(encoding="utf-8"))["cards"]}
SKILLS = json.loads((ROOT / "data" / "skill_taxonomy.json").read_text(encoding="utf-8"))
RAW = json.loads((HERE / "COMBOS.json").read_text(encoding="utf-8"))


def _texts(entry: dict) -> list[str]:
    out = [entry["wins"]]
    for p in entry["plays"]:
        out += [p["name"], p["how"], p["needs"], p["fails"]]
    return out + list(entry.get("watch") or [])


def _good() -> dict:
    return copy.deepcopy(RAW["griza"])


def _set(e: dict, path: str, text: str) -> dict:
    """Write `text` at `path` ("wins", "plays.2.how", "watch.1") and give it one placeholder source per sentence."""
    parts = path.split(".")
    if parts[0] == "wins":
        e["wins"] = text
    elif parts[0] == "plays":
        e["plays"][int(parts[1]) - 1][parts[2]] = text
    else:
        e["watch"][int(parts[1]) - 1] = text
    e["sources"][path] = ["test"] * combos._sentences(text)
    return e


def _play(e: dict, word: str) -> dict:
    return next(p for p in e["plays"] if word in p["name"])


def _skill_text(name: str) -> str:
    return " ".join(SKILLS[name]["levels"].values())


class Interface(unittest.TestCase):
    def test_griza_sheet_is_text(self):
        s = combos.sheet("griza")
        self.assertIsInstance(s, str)
        self.assertIn("Spirit Master", s)

    def test_key_forms(self):
        want = combos.sheet("griza")
        for k in ("Griza", "GRIZA", " griza ", "Griza, Lingering Wound", "Ihreniv"):
            with self.subTest(k=k):
                self.assertEqual(combos.sheet(k), want)

    def test_unknown_is_none(self):
        for k in ("nobody", "", None, "  "):
            with self.subTest(k=k):
                self.assertIsNone(combos.sheet(k))
                self.assertIsNone(combos.start_line(k))

    def test_seeker_without_entry_is_none(self):
        # every Seeker has a sheet now (step 2): drop one from a copy of the loaded data
        saved = combos._data()
        try:
            combos._DATA = {k: v for k, v in saved.items() if k != "sigrith"}
            self.assertIsNone(combos.sheet("sigrith"))
            self.assertIsNone(combos.start_line("sigrith"))
            self.assertIsNotNone(combos.sheet("griza"))
        finally:
            combos._DATA = saved

    def test_entry_keys_are_seeker_keys(self):
        self.assertLessEqual(set(RAW), set(core.SEEKER_CARDS.values()))

    def test_start_line(self):
        line = combos.start_line("Griza")
        self.assertIsInstance(line, str)
        self.assertNotIn("\n", line)
        self.assertRegex(line, r"`combos`")
        self.assertLess(len(line), 160)


class Shape(unittest.TestCase):
    def test_good_entry_passes(self):
        combos.validate("griza", _good())

    def _bad(self, change):
        e = _good()
        change(e)
        with self.assertRaises(ValueError):
            combos.validate("griza", e)

    def test_rejects_malformed(self):
        cases = {
            "no wins": lambda e: e.pop("wins"),
            "wins one sentence": lambda e: _set(e, "wins", "Relics win."),
            "wins four sentences": lambda e: _set(e, "wins", "A one. B two. C three. D four."),
            "two plays": lambda e: e.update(plays=e["plays"][:2]),
            "five plays": lambda e: e.update(plays=e["plays"] + e["plays"][:2]),
            "play without fails": lambda e: e["plays"][0].pop("fails"),
            "play with empty how": lambda e: e["plays"][0].update(how=" "),
            "play with extra field": lambda e: e["plays"][0].update(note="x"),
            "play not a dict": lambda e: e["plays"].__setitem__(0, "Spirit Master"),
            "unknown top field": lambda e: e.update(matchups="x"),
            "three watch items": lambda e: e.update(watch=["a.", "b.", "c."]),
            "empty watch": lambda e: e.update(watch=[]),
            "watch not a list": lambda e: e.update(watch="a."),
            "card name not in the database": lambda e: _set(e, "plays.2.how", "Play a heal (e.g. [Healing Lite])."),
            "deck card named without e.g.": lambda e: _set(e, "plays.2.how", "Play [Healing Light] on an ally."),
            "unclosed bracket": lambda e: _set(e, "plays.2.how", "Play a heal (e.g. [Healing Light)."),
            # M6: "e.g." somewhere before the card is not enough; the card must follow it directly
            "e.g. not directly before the card": lambda e: _set(
                e, "plays.2.how", "Heal an ally (e.g. a channel; you must hold [Somber Surrender])."
            ),
            "e.g. card outside parentheses": lambda e: _set(e, "plays.2.how", "Heal an ally, e.g. [Healing Light]."),
            # M1: an unbracketed card name in any case or possessive form, refused by validate() itself
            "lower-case card name": lambda e: _set(e, "plays.3.how", "pact of demise defeats your unit."),
            "possessive card name": lambda e: _set(e, "plays.3.how", "Pact of Demise's text defeats your unit."),
            "upper-case card name": lambda e: _set(e, "plays.3.how", "PACT OF DEMISE defeats your unit."),
            # another Seeker by name or by epithet
            "another Seeker named": lambda e: _set(e, "watch.1", "Polinore shoots from far away."),
            "another Seeker by epithet": lambda e: _set(e, "watch.1", "The Countess raises the dead."),
            # sources: one per sentence, for every text field, no stale paths
            "no sources": lambda e: e.pop("sources"),
            "a field without sources": lambda e: e["sources"].pop("plays.1.how"),
            "one source too few": lambda e: e["sources"]["wins"].pop(),
            "one source too many": lambda e: e["sources"]["wins"].append("extra"),
            "an empty source": lambda e: e["sources"]["wins"].__setitem__(0, " "),
            "a stale source path": lambda e: e["sources"].update({"plays.9.how": ["x"]}),
            "sources not an object": lambda e: e.update(sources=["x"]),
        }
        for name, change in cases.items():
            with self.subTest(name):
                self._bad(change)

    def test_rejects_an_over_length_sheet(self):
        """The size limit decides alone: one existing sentence padded inside (no new sentence, no new source)."""
        e = _good()
        p = e["plays"][0]
        base = p["how"].rstrip(".")
        size0 = len(combos.render("griza", e))
        # one character over the limit, then a long way over: both refused by the size alone
        for over in (1, 300):
            p["how"] = base + " " + "x" * (combos.MAX_CHARS - size0 + over - 1) + "."
            self.assertEqual(len(combos.render("griza", e)), combos.MAX_CHARS + over)
            with self.assertRaisesRegex(ValueError, r"characters, over 1800"):
                combos.validate("griza", e)
        p["how"] = base + " " + "x" * (combos.MAX_CHARS - size0 - 1) + "."
        self.assertEqual(len(combos.render("griza", e)), combos.MAX_CHARS)
        combos.validate("griza", e)  # at the limit: accepted

    def test_watch_is_optional(self):
        e = _good()
        e.pop("watch", None)
        for k in [k for k in e["sources"] if k.startswith("watch.")]:
            e["sources"].pop(k)
        combos.validate("griza", e)
        self.assertNotIn("Watch", combos.render("griza", e))

    def test_own_seeker_cards_need_no_eg(self):
        combos.validate("griza", _set(_good(), "plays.1.how", "Activate [Griza, Lingering Wound] and use [Ihreniv]."))

    def test_nested_parentheses_eg(self):
        combos.validate(
            "griza", _set(_good(), "plays.2.how", "Heal an ally (a swift works (e.g. [Somber Surrender])).")
        )

    def test_skill_names_holding_a_card_name_are_accepted(self):
        for text in (
            "Divine Retribution punishes a hit.",
            "Convoke Fallen calls a unit.",
            "Salvage the Flesh heals an ally.",
        ):
            with self.subTest(text=text):
                combos.validate("griza", _set(_good(), "watch.1", text))

    def test_abbreviations_are_not_sentence_ends(self):
        self.assertEqual(combos._sentences("Relics win vs. kills. Spirits act, i.e. they attack."), 2)
        self.assertEqual(combos._sentences("A heal (e.g. [Healing Light]) works. It wins."), 2)
        self.assertEqual(combos._sentences("A win averages 2.5 relics. A loss 1.3."), 2)

    def test_load_rejects_bad_file(self):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / "COMBOS.json"
            bad = {"griza": _good()}
            bad["griza"]["plays"] = bad["griza"]["plays"][:1]
            p.write_text(json.dumps(bad), encoding="utf-8")
            with self.assertRaises(ValueError):
                combos.load(p)
            p.write_text(json.dumps({"notaseeker": _good()}), encoding="utf-8")
            with self.assertRaises(ValueError):
                combos.load(p)


class Content(unittest.TestCase):
    def test_size_limit_every_entry(self):
        for key in RAW:
            with self.subTest(key=key):
                s = combos.sheet(key)
                self.assertLessEqual(len(s), combos.MAX_CHARS)
        self.assertEqual(combos.MAX_CHARS, 1800)

    def test_render_has_every_part(self):
        for key, e in RAW.items():
            s = combos.sheet(key)
            for p in e["plays"]:
                self.assertIn(p["name"], s)
            self.assertNotIn("[", s)
            self.assertNotIn("]", s)
            self.assertNotIn("sources", s.lower())

    def test_every_marked_card_exists(self):
        for key, e in RAW.items():
            for t in _texts(e):
                for name in re.findall(r"\[([^\]]+)\]", t):
                    with self.subTest(key=key, card=name):
                        self.assertIn(name, DB_NAMES)

    def test_no_unmarked_card_name(self):
        # the same check validate() makes, written out here on its own: no card name outside brackets, in any case
        skills = sorted((s for s in SKILLS if s not in DB_NAMES), key=len, reverse=True)
        for key, e in RAW.items():
            for t in _texts(e):
                bare = re.sub(r"\[[^\]]+\]", " ", t)
                for s in skills:
                    bare = re.sub(re.escape(s), " ", bare, flags=re.I)
                for name in DB_NAMES:
                    with self.subTest(key=key, card=name):
                        hit = re.search(r"(?<!\w)" + re.escape(name) + r"(?!\w)", bare, re.I)
                        self.assertIsNone(hit, t)


def _ngrams(text: str, n: int = 3) -> set:
    words = re.findall(r"[a-z0-9']+", _plain(text).lower())
    return {tuple(words[i : i + n]) for i in range(len(words) - n + 1)}


def _plain(text: str) -> str:
    return text.replace("[", "").replace("]", "")


class AllSeekers(unittest.TestCase):
    """Step 2 (spec 2.7): a sheet for every Seeker, shown to every agent seat at its first decision."""

    def test_every_seeker_key_has_a_sheet(self):
        self.assertEqual(set(RAW), set(core.SEEKER_CARDS.values()))
        self.assertEqual(len(RAW), 12)

    def test_every_decks_key_has_a_sheet(self):
        import decks

        self.assertEqual(set(decks.TAGS["decks"]), set(RAW))
        for key in decks.TAGS["decks"]:
            with self.subTest(key=key):
                self.assertIsInstance(combos.sheet(key), str)
                self.assertIsInstance(combos.start_line(key), str)

    def test_every_sheet_validates_and_renders_within_the_cap(self):
        data = combos.load()
        for key, entry in data.items():
            with self.subTest(key=key):
                combos.validate(key, entry)
                self.assertLessEqual(len(combos.render(key, entry)), combos.MAX_CHARS)
                self.assertLessEqual(len(combos.sheet(key)), 1800)

    def test_no_sheet_names_a_relic(self):
        """A relic is only had if claimed: no play, win line or watch item may rest on one (bracketed or not)."""
        cards = json.loads((ROOT / "data" / "card_database.json").read_text(encoding="utf-8"))["cards"]
        relics = sorted({c["name"] for c in cards if c.get("card_type") == "relic" and c.get("name")})
        self.assertTrue(relics)
        for key, e in RAW.items():
            text = _plain(" ".join(_texts(e)))
            for name in relics:
                with self.subTest(key=key, relic=name):
                    self.assertIsNone(re.search(r"(?<!\w)" + re.escape(name) + r"(?!\w)", text, re.I))

    def test_no_sentence_copies_a_decks_line(self):
        """The sheets are not DECKS.md again: each sentence shares under 80% of its word 3-grams with any one line."""
        lines = [ln for ln in (HERE / "DECKS.md").read_text(encoding="utf-8").splitlines() if ln.strip()]
        grams = [g for g in (_ngrams(ln) for ln in lines) if g]
        for key, e in RAW.items():
            if key == "griza":
                continue
            for t in _texts(e):
                for s in re.split(r"(?<=[.!?])\s+", t):
                    mine = _ngrams(s)
                    if len(mine) < 3:
                        continue
                    worst = max(len(mine & g) / len(mine) for g in grams)
                    with self.subTest(key=key, sentence=s):
                        self.assertLess(worst, 0.8)


class ThunderstepsPushes(unittest.TestCase):
    """Review (content 4): each push of the upgraded charge by its own rule. Knockback 5 (Brutal Charge) pushes on a
    hit before the damage (registry.lua), so a prevented hit still pushes; only Thunderous Devastation's push is the
    damage dealt (spells.lua, owner ruling 2026-12-24)."""

    def test_play_1_fails_names_each_push(self):
        play = RAW["thundersteps"]["plays"][0]
        self.assertEqual(play["name"], "The Seeker's upgraded charge")
        fails = play["fails"]
        self.assertNotIn("a prevented hit pushes nothing", fails)
        self.assertIn("Knockback 5 pushes on any hit, before the damage, even one later prevented", fails)
        self.assertIn("the channel's own push comes after the attack and is the damage dealt", fails)
        # the win line it must agree with
        self.assertIn("the push comes before the damage", RAW["thundersteps"]["wins"])


class SetupBidLines(unittest.TestCase):
    """Spec 2.5 / brief decision 3: nothing steers a seat toward winning the setup bid; the mechanism only."""

    def test_griza_strategy_line_names_the_trade_not_the_win(self):
        import decks

        guide = " ".join(decks.STRATEGY["griza"]["guide"])
        self.assertNotIn("the bid for that corner often decide", guide)
        self.assertIn(
            "- Two claims in round 1 come from units placed near the husks; the setup-bid winner picks the corner or "
            "round-1 initiative and hands the other to the opponent.",
            decks.STRATEGY["griza"]["guide"],
        )
        written = json.loads((HERE / "STRATEGY.json").read_text(encoding="utf-8"))
        self.assertEqual(written, json.loads(decks.strategy_json()), "run python scripts/agent_bridge/decks.py")

    def test_handbook_states_the_mechanism_without_a_figure(self):
        hb = (HERE / "HANDBOOK.md").read_text(encoding="utf-8")
        self.assertIn("the winner picks the corner or round-1 initiative and the other seat gets the other", hb)
        self.assertNotIn("35 of 72", hb)
        self.assertNotRegex(hb, r"won 35")

    def test_handbook_points_at_the_sheet(self):
        hb = (HERE / "HANDBOOK.md").read_text(encoding="utf-8")
        line = next((ln for ln in hb.splitlines() if "Seeker's sheet" in ln), None)
        self.assertIsNotNone(line)
        self.assertEqual(
            line, "- Your Seeker's sheet is shown once at your first decision; `combos sheet` shows it again."
        )


class GrizaNumbers(unittest.TestCase):
    """The rules figures in Griza's sheet, pinned to the skill data so a wrong value goes red."""

    def setUp(self):
        self.e = RAW["griza"]

    def test_spirit_master_range_and_cost(self):
        p = _play(self.e, "Spirit Master")
        inches = int(re.search(r"within (\d+) inches", _skill_text("Spirit Master")).group(1))
        self.assertEqual(int(re.search(r"within (\d+) inches", p["how"]).group(1)), inches)
        self.assertEqual(
            int(re.search(r"pays (\d+) AP per attack", p["how"]).group(1)), SKILLS["Spirit Master"]["ap_cost"]
        )
        self.assertIn("line of effect", p["how"])

    def test_spirit_master_the_spirit_itself_within_1_inch(self):
        # C (Griza run 5): "Engage the target with a Spirit first" read as reach by the Spirit's own Reach; the attack
        # uses Griza's abilities, so the Spirit itself stands within 1"
        self.assertIn("within 1 inch of the target (its Reach does not count)", _play(self.e, "Spirit Master")["needs"])

    def test_spirit_master_retaliation_answers_the_spirit(self):
        # FAQ p31 SPIRIT MASTER: "A: The spirit who performed the attack." (graze and Riposte: "Yes")
        faq = (ROOT / "docs" / "reference" / "faq_july2026.md").read_text(encoding="utf-8")
        self.assertIn("A: The spirit who performed the attack.", faq)
        self.assertIn("Counterattack or Riposte hits the Spirit.", _play(self.e, "Spirit Master")["fails"])

    def test_spirit_master_attacks_an_activation(self):
        """ "up to two": an activation's AP (game_rules.md: "It gains **2 Action Points (AP)**") over Spirit Master's
        ap_cost (data/skill_taxonomy.json)."""
        rules = (ROOT / "docs" / "reference" / "game_rules.md").read_text(encoding="utf-8")
        ap = int(re.search(r"It gains \*\*(\d+) Action Points \(AP\)\*\*", rules).group(1))
        words = {1: "one", 2: "two", 3: "three", 4: "four"}
        got = re.search(r"pays \d+ AP per attack, up to (\w+)\.", _play(self.e, "Spirit Master")["how"]).group(1)
        self.assertEqual(got, words[ap // SKILLS["Spirit Master"]["ap_cost"]])

    def test_last_wail_budget(self):
        p = _play(self.e, "Last Wail")
        ap = int(re.search(r"up to (\d+) AP", _skill_text("Last Wail")).group(1))
        self.assertEqual(int(re.search(r"up to (\d+) AP", p["how"]).group(1)), ap)

    def test_essence_burst_is_the_spell_cost(self):
        self.assertIn("that spell's cost", _skill_text("Essence Burst"))
        self.assertIn("the spell's printed cost", _play(self.e, "Essence Burst")["how"])

    def test_soul_sacrifice_only_in_her_activation(self):
        self.assertIn("During this unit's activation", _skill_text("Soul Sacrifice"))
        self.assertIn("only in her own activation", " ".join(self.e["watch"]))


class GrizaRulings(unittest.TestCase):
    """Owner's rulings 2026-12-20 behind the sheet: each sentence's source names the ruling, and the Last Wail
    sentence says what the engine does, pinned to the engine's own condition."""

    LEGACIES = ROOT / "lua" / "effects" / "legacies.lua"

    def setUp(self):
        self.e = RAW["griza"]

    def test_essence_burst_printed_cost_is_an_owner_ruling(self):
        src = self.e["sources"]["plays.3.how"][1]
        self.assertIn("owner ruling 2026-12-20", src)
        self.assertIn("printed cost", src)

    def test_soul_sacrifice_above_the_cost_is_an_owner_ruling(self):
        src = self.e["sources"]["plays.3.needs"][1]
        self.assertIn("owner ruling 2026-12-20", src)
        self.assertNotIn("Q3", src)
        self.assertIn("stays above the cost", _play(self.e, "Essence Burst")["needs"])

    def _spirit_test(self) -> str:
        """The body of the engine's Last Wail subject test (lua/effects/legacies.lua `_last_wail_spirit`)."""
        src = self.LEGACIES.read_text(encoding="utf-8")
        m = re.search(r"\nlocal function _last_wail_spirit\(unit, player_key\)\n(.*?)\nend\n", src, re.S)
        self.assertIsNotNone(m, "the engine's Last Wail subject test moved or was renamed: re-read it, fix the sheet")
        return m.group(1)

    def test_last_wail_engine_condition_counts_griza_herself(self):
        """The engine offers Last Wail for any defeated unit its seat owns whose card has the Spirit subtype (or that
        an item made a Spirit); nothing leaves out the Seeker. Griza's own card is a Spirit, so her own defeat is
        offered. If the engine's condition changes, this goes red and the sheet must follow it."""
        body = self._spirit_test()
        code = "\n".join(ln.split("--", 1)[0] for ln in body.splitlines())
        self.assertIn("(unit._entrapped_true_owner or unit.owner) ~= player_key", code)
        self.assertIn('EffectRegistry.card_has_subtype(unit.card_name, "Spirit")', code)
        self.assertIn("unit.spirit_type", code)
        for word in ("seeker", "card_type", "_id ==", "legacy", "source"):
            self.assertNotIn(word, code.lower(), f"the subject test now reads {word!r}: does Griza still count?")
        src = self.LEGACIES.read_text(encoding="utf-8")
        reg = re.search(r"function Legacies\._register_last_wail\(player_key\)\n(.*?)\nend\n", src, re.S).group(1)
        self.assertEqual(reg.count("_last_wail_spirit(unit, player_key)"), 2, "both doors use the subject test")
        cards = json.loads((ROOT / "data" / "card_database.json").read_text(encoding="utf-8"))["cards"]
        griza = next(c for c in cards if c["name"] == "Griza, Lingering Wound")
        self.assertIn("Spirit", griza.get("subtypes") or [])
        p = _play(self.e, "Last Wail")
        self.assertIn("Griza's own defeat counts", p["how"])
        self.assertTrue(any("_last_wail_spirit" in s for s in self.e["sources"]["plays.4.how"]))

    # the whole body of `_last_wail_spirit`, comments and indentation left out, as read on 2026-12-20
    LAST_WAIL_BODY = (
        "if not unit or (unit._entrapped_true_owner or unit.owner) ~= player_key then\n"
        "return false\n"
        "end\n"
        'local is_spirit = EffectRegistry.card_has_subtype(unit.card_name, "Spirit")\n'
        "if not is_spirit and unit.spirit_type then\n"
        "is_spirit = true\n"
        "end\n"
        "return is_spirit == true"
    )

    def test_last_wail_engine_condition_is_pinned_whole(self):
        """Any change to the engine's condition (an exclusion by card name, by rank, by a flag: fix round 2026-12-20,
        M19 / M20) turns this red, whatever words it uses."""
        lines = [ln.split("--", 1)[0].strip() for ln in self._spirit_test().splitlines()]
        body = "\n".join(ln for ln in lines if ln)
        self.assertEqual(
            body,
            self.LAST_WAIL_BODY,
            "the engine's Last Wail condition changed: re-check Griza's sheet (COMBOS.json, \"Griza's own defeat "
            'counts"), then update LAST_WAIL_BODY',
        )


if __name__ == "__main__":
    unittest.main()
