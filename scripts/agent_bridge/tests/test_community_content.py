"""The community content of the `plan` community mode (COMMUNITY_PLAN.json, COMBOS_COMMUNITY.json,
MATCHUPS_COMMUNITY.json, notes_community.json, the setup block of HANDBOOK_COMMUNITY.md): community_content.py's
loaders and its validate(), checked against the tags the running connector makes (notes_view, mine_lessons, threats),
and the content fixes of the step 12 review (round 3).

python -m unittest tests.test_community_content   (from scripts/agent_bridge)
"""

from __future__ import annotations

import copy
import hashlib
import json
import os
import re
import sys
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parents[1]
ROOT = HERE.parents[1]
sys.path.insert(0, str(HERE))
import combos as CB  # noqa: E402
import community_content as CC  # noqa: E402
import mine_lessons as ML  # noqa: E402
import notes_view as NV  # noqa: E402
import threats as T  # noqa: E402

PLAN = json.loads((HERE / "COMMUNITY_PLAN.json").read_text(encoding="utf-8"))
COMBOS = json.loads((HERE / "COMBOS_COMMUNITY.json").read_text(encoding="utf-8"))
MATCHUPS = json.loads((HERE / "MATCHUPS_COMMUNITY.json").read_text(encoding="utf-8"))
NOTES = json.loads((HERE / "notes_community.json").read_text(encoding="utf-8"))
HB_COMMUNITY = (HERE / "HANDBOOK_COMMUNITY.md").read_text(encoding="utf-8")
DECKS = json.loads((ROOT / "data" / "card_effect_tags.json").read_text(encoding="utf-8"))["decks"]
# the general block of HANDBOOK_COMMUNITY.md (between <!-- block --> and <!-- /block -->) with the setup markers
# stripped: the general and seeker modes read it byte for byte. Re-pinned 2026-12-27 for the owner's trade-off rewrite
# (three lines: round-1 deployment, the key unit late, the held counter; TestAdviceIsWeighedNotObeyed)
GENERAL_BLOCK_SHA = "e56cb837595b3b86052a5e487e71f288828798100ba737577109bb8a901c513e"
BLOCK_RX = re.compile(r"<!-- block -->\n(.*?)<!-- /block -->", re.S)

# R8: the tags are the RUNNING connector's, read at test time, never a list widened here
KNOWN, NOTE_EFFECTS, MATCHUP_EFFECTS = CC.runtime_tags()


def _all(**kw) -> list:
    args = {
        "plan": PLAN,
        "combos": COMBOS,
        "matchups": MATCHUPS,
        "notes": NOTES,
        "handbook_community": HB_COMMUNITY,
    }
    args.update(kw)
    return CC.problems(**args)


def _note(nid: str) -> dict:
    return next(n for n in NOTES["notes"] if n["id"] == nid)


def _matchup(mid: str) -> dict:
    return next(m for m in MATCHUPS if m["id"] == mid)


def _general(gid: str) -> dict:
    return next(g for g in PLAN["general"]["items"] if g["id"] == gid)


def _own_extra(key: str) -> list:
    return sorted(c for c, k in ML.SEEKER_CARD_KEYS.items() if k == key)


class TestTheFilesAreValid(unittest.TestCase):
    def test_every_file_passes(self):
        self.assertEqual(_all(), [])

    def test_validate_reads_the_files_itself(self):
        CC.validate()  # raises on a problem

    def test_loaders(self):
        self.assertEqual(CC.load_plan(), PLAN)
        self.assertEqual(CC.load_combos(), COMBOS)
        self.assertEqual(CC.load_matchups(), MATCHUPS)
        self.assertEqual(CC.load_notes(), NOTES)

    def test_validate_raises_with_every_problem(self):
        p = copy.deepcopy(PLAN)
        p["nartak"]["seeker_round"] = 7
        with self.assertRaises(ValueError) as e:
            CC.validate(plan=p)
        self.assertIn("seeker_round", str(e.exception))

    def test_the_sources_exist_when_the_notes_folder_is_given(self):
        d = os.environ.get("MSTATS_NOTES_DIR")
        if not d:
            self.skipTest("MSTATS_NOTES_DIR not set: the community material is not in the repo")
        self.assertEqual(_all(sources_dir=Path(d)), [])
        self.assertTrue(_all(sources_dir=Path(d) / "nothing_here"))


class TestRuntimeTags(unittest.TestCase):
    """R8: a tag nothing computes must be refused; the oracle is the running code, not a list in this test."""

    def test_known_cond_is_notes_views(self):
        self.assertIs(KNOWN, NV.KNOWN_COND)
        for t in ("charge_lands_alone", "enemy_key_unsupported:6", "enemy_key_alone:7", "enemy_hit_alive_in_reach"):
            self.assertEqual(t in KNOWN, NV.cond_known(t), t)

    def test_note_effects_are_what_notes_view_makes(self):
        self.assertEqual(set(NOTE_EFFECTS), set(ML.EFFECT_TAGS) | set(ML.COMMUNITY_EFFECT_TAGS))
        for t in ("swarm", "push_pull", "ranged_units"):  # threats' counted tags: no note can be keyed on them
            self.assertNotIn(t, NOTE_EFFECTS)

    def test_matchup_effects_are_what_threats_makes(self):
        made = set(ML.EFFECT_TAGS) | set(ML.COMMUNITY_EFFECT_TAGS)
        for key, deck in DECKS.items():
            made |= T.deck_tags(dict(deck), _own_extra(key))
        self.assertEqual(set(MATCHUP_EFFECTS), made)
        self.assertLessEqual({"swarm", "push_pull", "ranged_units"}, set(MATCHUP_EFFECTS))

    def test_every_note_cond_is_one_notes_view_knows(self):
        for n in NOTES["notes"]:
            for t in n["when"].get("cond") or []:
                self.assertTrue(NV.cond_known(t), (n["id"], t))

    def test_every_note_effect_is_one_notes_view_makes(self):
        for n in NOTES["notes"]:
            for t in n["keys"].get("effects") or []:
                side, _, bare = t.partition(":")
                self.assertIn(side, ("own", "enemy"))
                self.assertTrue(bare in ML.EFFECT_TAGS or bare in ML.COMMUNITY_EFFECT_TAGS, (n["id"], t))

    def test_a_cond_nothing_computes_is_refused(self):
        for cond in ("enemy_hit_alive_in_reach", "enemy_left:swarm", "enemy_left:ranged_units"):
            n = copy.deepcopy(NOTES)
            next(x for x in n["notes"] if x["id"] == "S13")["when"]["cond"] = [cond]
            out = _all(notes=n)
            self.assertTrue(any(cond in x for x in out), (cond, out))

    def test_a_note_keyed_on_a_counted_tag_is_refused(self):
        n = copy.deepcopy(NOTES)
        next(x for x in n["notes"] if x["id"] == "S13")["keys"]["effects"] = ["enemy:swarm"]
        self.assertTrue(any("enemy:swarm" in x for x in _all(notes=n)))

    def test_a_matchup_effect_threats_does_not_make_is_refused(self):
        m = copy.deepcopy(MATCHUPS)
        _m = next(x for x in m if x["id"] == "M2")
        _m["enemy_effects"] = ["forced_move"]
        self.assertTrue(any("forced_move" in x for x in _all(matchups=m)))

    def test_the_old_widened_lists_are_gone(self):
        for name in ("NEW_COND_TAGS", "NEW_NUMBER_COND", "NEW_EFFECT_TAGS"):
            self.assertFalse(hasattr(CC, name), name)


class TestTextChecks(unittest.TestCase):
    """Every shown text: card and skill names, the numbers they claim, no paths, no internal names."""

    def _plan_with(self, field: str, text: str, key: str = "griza") -> list:
        p = copy.deepcopy(PLAN)
        p[key][field] = text
        return _all(plan=p)

    def test_a_true_text_passes(self):
        self.assertEqual(self._plan_with("r1", "Griza (DEF 16, 14 health) need not attack early."), [])

    def test_a_wrong_stat_after_a_seeker_name(self):
        out = self._plan_with("r1", "Griza (DEF 15, 14 health) need not attack early.")
        self.assertTrue(any("DEF" in x and "16" in x for x in out), out)

    def test_a_wrong_health_after_a_seeker_name(self):
        out = self._plan_with("r1", "Griza (DEF 16, 13 health) need not attack early.")
        self.assertTrue(any("health" in x and "14" in x for x in out), out)

    def test_a_wrong_health_after_herself(self):
        out = self._plan_with("carriers", "Not Nar'Tak herself (DEF 11, 15 health).", key="nartak")
        self.assertTrue(any("health" in x and "16" in x for x in out), out)

    def test_a_wrong_cost_in_brackets(self):
        n = copy.deepcopy(NOTES)
        x = next(y for y in n["notes"] if y["id"] == "P-morrida-10")
        x["text"] = x["text"].replace("Thrice Murdered (8)", "Thrice Murdered (7)")
        out = _all(notes=n)
        self.assertTrue(any("Thrice Murdered" in y and "8" in y for y in out), out)

    def test_a_wrong_speed_read_by_the_card_facts_guard(self):
        p = copy.deepcopy(PLAN)
        p["ingor"]["r1"] = p["ingor"]["r1"].replace("Cursehost Boar SPD 8", "Cursehost Boar SPD 7")
        self.assertNotEqual(p["ingor"]["r1"], PLAN["ingor"]["r1"])
        self.assertTrue(_all(plan=p))

    def test_a_wrong_skill_level(self):
        out = self._plan_with("r2", "Kar-Mamok moves last (Shielded 3 holds while he is refreshed).", key="liena")
        self.assertTrue(any("Shielded 3" in y for y in out), out)

    def test_a_misspelt_card_name(self):
        p = copy.deepcopy(PLAN)
        p["polinore"]["r1"] = p["polinore"]["r1"].replace("Spellbound Gargoyles", "Spellbound Gargoils")
        self.assertNotEqual(p["polinore"]["r1"], PLAN["polinore"]["r1"])
        out = _all(plan=p)
        self.assertTrue(any("Spellbound Gargoils" in y for y in out), out)

    def test_plural_and_sentence_start_names_pass(self):
        self.assertEqual(self._plan_with("r1", "Bank Stone's Dominance echo; Conclave Scholars wait."), [])

    def test_a_local_path(self):
        out = self._plan_with("r1", "See C:/games/notes.md for the rest.")
        self.assertTrue(any("path" in y for y in out), out)

    def test_a_home_folder(self):
        out = self._plan_with("r1", "See /home/someone/notes for the rest.")
        self.assertTrue(any("path" in y for y in out), out)

    def test_a_seed_or_game_name(self):
        for text in ("As in seed 3, wait.", "As in game b4p_s5, wait."):
            out = self._plan_with("r1", text)
            self.assertTrue(out, text)

    def test_a_seeker_key_in_lower_case(self):
        out = self._plan_with("r1", "Against nartak, wait.")
        self.assertTrue(any("Seeker key" in y for y in out), out)

    def test_a_relic_presented_as_a_seekers_own(self):
        out = self._plan_with("carriers", "The guide likes Thundersteps (Trapjaw Chain) as a carrier.", "thundersteps")
        self.assertTrue(any("relic" in y for y in out), out)


class TestNumbers(unittest.TestCase):
    """R32: the number forms beyond `Card STAT N` / `N health` / `(N)`, each against the printed card."""

    def _carriers(self, text: str) -> list:
        p = copy.deepcopy(PLAN)
        p["thundersteps"]["carriers"] = text
        return _all(plan=p)

    def test_a_relic_bonus(self):
        base = PLAN["thundersteps"]["carriers"]
        self.assertIn("+6 RNG", base)
        out = self._carriers(base.replace("+6 RNG", "+9 RNG"))
        self.assertTrue(any("Trapjaw Chain" in x and "+6" in x for x in out), out)
        self.assertTrue(any("Tempest Scepter" in x and "+6" in x for x in out), out)

    def test_a_skill_bonus(self):
        how = COMBOS["thundersteps"]["plays"][2]["how"]
        self.assertIn("Berserk 2 adds +2 POW", how)
        c = copy.deepcopy(COMBOS)
        c["thundersteps"]["plays"][2]["how"] = how.replace("+2 POW", "+3 POW")
        self.assertTrue(any("+3 POW" in x for x in _all(combos=c)))

    def test_a_possessive_skill_bonus(self):
        needs = COMBOS["nartak"]["plays"][0]["needs"]
        self.assertIn("Stance's +2 ACC", needs)
        c = copy.deepcopy(COMBOS)
        c["nartak"]["plays"][0]["needs"] = needs.replace("+2 ACC", "+3 ACC")
        self.assertTrue(any("+3 ACC" in x for x in _all(combos=c)))

    def test_cost_written_out(self):
        for text in (
            "Boneclaw Raider, cost 2, runs relics.",
            "Boneclaw Raider costs 2 and runs relics.",
            "A 2-echo Boneclaw Raider runs relics.",
            "Boneclaw Raider (cost 2) runs relics.",
        ):
            out = self._carriers(text)
            self.assertTrue(any("Boneclaw Raider" in x and "6" in x for x in out), (text, out))
        self.assertEqual(self._carriers("A 6-echo Boneclaw Raider runs relics."), [])
        self.assertEqual(self._carriers("Boneclaw Raider, cost 6, runs relics."), [])

    def test_a_skill_level_the_named_card_does_not_print(self):
        w = COMBOS["morrida"]["watch"][0]
        self.assertIn("(Swarm 2)", w)
        c = copy.deepcopy(COMBOS)
        c["morrida"]["watch"][0] = w.replace("(Swarm 2)", "(Swarm 1)")
        out = _all(combos=c)
        self.assertTrue(any("Swarm 1" in x and "Stitched Corpse" in x for x in out), out)

    def test_the_guarantee_is_written_down(self):
        doc = CC.__doc__
        for form in ("+N STAT", "N-echo", "cost N", "are not checked"):
            self.assertIn(form, doc)


class TestPlan(unittest.TestCase):
    def test_an_unknown_seeker_key(self):
        p = copy.deepcopy(PLAN)
        p["bogus"] = copy.deepcopy(p["griza"])
        self.assertTrue(any("bogus" in x for x in _all(plan=p)))

    def test_a_round_range_out_of_bounds(self):
        p = copy.deepcopy(PLAN)
        p["general"]["items"][0]["rounds"] = [1, 5]
        self.assertTrue(any("rounds" in x for x in _all(plan=p)))
        p["general"]["items"][0]["rounds"] = [3, 2]
        self.assertTrue(any("rounds" in x for x in _all(plan=p)))

    def test_seeker_round(self):
        p = copy.deepcopy(PLAN)
        p["nartak"]["seeker_round"] = 5
        self.assertTrue(any("seeker_round" in x for x in _all(plan=p)))
        p["nartak"]["seeker_round"] = None
        self.assertEqual(_all(plan=p), [])

    def test_an_unknown_field(self):
        p = copy.deepcopy(PLAN)
        p["griza"]["r5"] = "Later."
        self.assertTrue(any("r5" in x for x in _all(plan=p)))

    def test_a_role_must_be_press_or_make_them_come(self):
        p = copy.deepcopy(PLAN)
        p["griza"]["role"] = "attack"
        self.assertTrue(any("role" in x for x in _all(plan=p)))

    def test_a_field_over_the_plans_cap(self):
        p = copy.deepcopy(PLAN)
        p["polinore"]["role"] = "press " + "x" * 80
        self.assertTrue(any("role" in x and "80" in x for x in _all(plan=p)))

    def test_sources_per_entry(self):
        for path in (("general", "items", 0), ("griza",)):
            p = copy.deepcopy(PLAN)
            e = p
            for k in path:
                e = e[k]
            e["sources"] = []
            self.assertTrue(any("sources" in x for x in _all(plan=p)), path)

    def test_a_source_that_is_a_path(self):
        p = copy.deepcopy(PLAN)
        p["griza"]["sources"] = ["C:/notes/video_ponza_griza.md"]
        self.assertTrue(any("source" in x for x in _all(plan=p)))

    def test_ids_name_only_fields_with_text(self):
        p = copy.deepcopy(PLAN)
        p["thundersteps"]["ids"]["r3"] = ["P-thundersteps-4"]  # r3 is null
        self.assertTrue(any("ids" in x for x in _all(plan=p)))

    def test_ids_are_advice_ids(self):
        p = copy.deepcopy(PLAN)
        p["griza"]["ids"]["r1"] = ["griza one"]
        self.assertTrue(any("ids" in x for x in _all(plan=p)))

    def test_duplicate_general_ids(self):
        p = copy.deepcopy(PLAN)
        p["general"]["items"][1]["id"] = p["general"]["items"][0]["id"]
        self.assertTrue(any("duplicate" in x for x in _all(plan=p)))

    def test_the_general_items(self):
        got = [(g["id"], g["rounds"]) for g in PLAN["general"]["items"]]
        self.assertEqual(
            got, [("S8", [1, 4]), ("S7-beacons", [1, 2]), ("S16", [1, 2]), ("S11", [2, 4]), ("S10", [2, 4])]
        )

    def test_exclude_names_general_items(self):
        p = copy.deepcopy(PLAN)
        p["polinore"]["exclude"] = ["S99"]
        self.assertTrue(any("exclude" in x for x in _all(plan=p)))
        p["polinore"]["exclude"] = "S10"
        self.assertTrue(any("exclude" in x for x in _all(plan=p)))

    def test_an_item_lives_in_one_place(self):
        p = copy.deepcopy(PLAN)
        p["general"]["items"].append(
            {"id": "S13", "rounds": [2, 4], "text": "Keep a counter.", "sources": ["article_8_lessons.txt"]}
        )
        self.assertTrue(any("S13" in x and "one place" in x for x in _all(plan=p)))


class TestPlanSwaps(unittest.TestCase):
    """Decision 6: in plan mode the W1 swap points at the plan's role check (the general and seeker modes keep it)."""

    def test_the_w1_swap_names_the_role_check(self):
        swaps = CC.plan_swaps()
        self.assertEqual(len(swaps), 1)
        old, new = swaps[0]
        self.assertEqual(old, "Play proactively and aggressively: make something happen every round.")
        self.assertIn("role check", new)
        self.assertNotIn("below", new)

    def test_the_swap_must_be_one_of_the_handbook_swaps(self):
        p = copy.deepcopy(PLAN)
        p["plan_swaps"][0]["old"] = "Play proactively: never wait."
        self.assertTrue(any("plan_swaps" in x for x in _all(plan=p)))

    def test_the_general_swap_is_unchanged(self):
        self.assertIn("(the community advice below)", HB_COMMUNITY)


class TestSetupBlock(unittest.TestCase):
    """The owner's plan-mode starting text: the swaps plus S1-S4 only, marked inside the general block."""

    def test_the_setup_block_is_s1_to_s4(self):
        lines = [x for x in CC.setup_block().split("\n") if x.startswith("- ")]
        self.assertEqual(len(lines), 4)
        for line, head in zip(
            lines, ("- Terrain helps", "- Husk placement", "- Mulligan a hand", "- A Unique you"), strict=True
        ):
            self.assertTrue(line.startswith(head), line)
        self.assertNotIn("<!--", CC.setup_block())
        self.assertNotIn("Round 1: deploy", CC.setup_block())

    def test_the_setup_block_keeps_the_heading(self):
        self.assertTrue(CC.setup_block().startswith("## Community advice"))
        self.assertTrue(CC.setup_block().endswith("\n"))

    def test_the_general_block_unchanged_once_the_markers_are_stripped(self):
        block = BLOCK_RX.search(HB_COMMUNITY).group(1)
        self.assertIn(CC.SETUP_OPEN, block)  # the markers are in the file
        self.assertIn(CC.SETUP_CLOSE, block)
        stripped = CC.strip_setup_markers(block)
        self.assertEqual(hashlib.sha256(stripped.encode()).hexdigest(), GENERAL_BLOCK_SHA)

    def test_strip_leaves_a_block_without_markers_alone(self):
        self.assertEqual(CC.strip_setup_markers("- a\n- b\n"), "- a\n- b\n")

    def test_the_files_need_the_setup_block(self):
        hb = HB_COMMUNITY.replace(CC.SETUP_OPEN + "\n", "").replace(CC.SETUP_CLOSE + "\n", "")
        self.assertTrue(any("setup block" in x for x in _all(handbook_community=hb)))

    def test_no_setup_block_without_markers(self):
        self.assertEqual(CC.setup_block("<!-- block -->\n## X\n- a\n<!-- /block -->\n"), "")


class TestCombos(unittest.TestCase):
    def _with(self, key: str, i: int, field: str, value) -> list:
        c = copy.deepcopy(COMBOS)
        if value is None:
            c[key]["plays"][i].pop(field)
        else:
            c[key]["plays"][i][field] = value
        return _all(combos=c)

    def test_an_unknown_bracketed_card(self):
        how = COMBOS["griza"]["plays"][0]["how"] + " [Unmakes] too."  # a plural passes the name check: only this
        out = self._with("griza", 0, "how", how)
        self.assertTrue(any("[Unmakes] is not a card" in x for x in out), out)

    def test_cards_must_list_every_bracketed_deck_card(self):
        out = self._with("morrida", 0, "cards", ["Deadeye Archer"])
        self.assertTrue(any("Disembody" in x for x in out), out)

    def test_cards_must_be_bracketed_in_the_play(self):
        out = self._with("griza", 0, "cards", ["Rush of Salvation", "Tragedy of Greed"])
        self.assertTrue(any("Tragedy of Greed" in x for x in out), out)

    def test_a_bare_deck_card(self):
        out = self._with("griza", 0, "fails", "Send Tragedy of Greed: it can take it.")
        self.assertTrue(any("Tragedy of Greed" in x and "[" in x for x in out), out)

    def test_an_unknown_play_field(self):
        out = self._with("griza", 0, "when", "always")
        self.assertTrue(any("when" in x for x in out), out)

    def test_sources_per_play(self):
        c = copy.deepcopy(COMBOS)
        del c["thundersteps"]["sources"]["plays.2"]
        self.assertTrue(any("plays.2" in x for x in _all(combos=c)))
        c = copy.deepcopy(COMBOS)
        c["griza"]["sources"]["plays.2"] = ["video_ponza_griza.md"]
        self.assertTrue(any("plays.2" in x for x in _all(combos=c)))

    def test_a_watch_naming_a_card_not_bracketed(self):
        c = copy.deepcopy(COMBOS)
        c["morrida"]["watch"][0] = c["morrida"]["watch"][0].replace("[Umberland Shade]", "Umberland Shade")
        self.assertNotEqual(c["morrida"]["watch"][0], COMBOS["morrida"]["watch"][0])
        self.assertTrue(any("Umberland Shade" in x for x in _all(combos=c)))


class TestComboIds(unittest.TestCase):
    """R21 / decision 8: every play carries the advice ids it delivers; every watch line too (watch_ids)."""

    IDS = {
        "nartak": [["P-nartak-17"]],
        "thundersteps": [["P-thundersteps-13"], ["P-thundersteps-20"], ["P-thundersteps-22"]],
        "jonru": [["P-jonru-7"]],
        "polinore": [["P-polinore-9"]],
        "morrida": [["P-morrida-13"]],
        "griza": [["P-griza-8"]],
    }

    def test_each_play_carries_its_ids(self):
        got = {k: [p["ids"] for p in e["plays"]] for k, e in COMBOS.items() if k != "about"}
        self.assertEqual(got, self.IDS)

    def test_the_watch_line_carries_its_ids(self):
        self.assertEqual(COMBOS["morrida"]["watch_ids"], [["P-morrida-7"]])

    def test_a_play_without_ids_is_refused(self):
        c = copy.deepcopy(COMBOS)
        c["griza"]["plays"][0].pop("ids")
        self.assertTrue(any("griza play 1" in x and "ids" in x for x in _all(combos=c)))
        c["griza"]["plays"][0]["ids"] = []
        self.assertTrue(any("griza play 1" in x and "ids" in x for x in _all(combos=c)))

    def test_watch_ids_one_per_watch_line(self):
        c = copy.deepcopy(COMBOS)
        c["morrida"]["watch_ids"] = []
        self.assertTrue(any("watch_ids" in x for x in _all(combos=c)))
        c = copy.deepcopy(COMBOS)
        c["morrida"].pop("watch_ids")
        self.assertTrue(any("watch_ids" in x for x in _all(combos=c)))

    def test_matchup_ids_are_required(self):
        m = copy.deepcopy(MATCHUPS)
        m[0].pop("ids")
        self.assertTrue(any(m[0]["id"] in x for x in _all(matchups=m)))


class TestRenderersAreNotHere(unittest.TestCase):
    """R31: the shown forms are combos.community_block, threats.matchup_trailer and game_plan's seed; this module
    keeps no second copy of them. The content's gating is checked through the real renderers."""

    def test_no_duplicate_renderers(self):
        for name in ("combos_block", "matchups_for", "plan_entry", "general_for_round"):
            self.assertFalse(hasattr(CC, name), name)

    def test_a_play_shows_only_with_its_cards(self):
        deck = dict(DECKS["morrida"])
        block, _ids = CB.community_block("morrida", deck, COMBOS)
        self.assertIn("Disembody, then a double shot", block)
        self.assertIn("Watch:", block)
        deck.pop("Disembody")
        block, _ids = CB.community_block("morrida", deck, COMBOS)
        self.assertNotIn("Disembody", block)
        self.assertIn("Watch:", block)
        deck.pop("Umberland Shade")
        self.assertIsNone(CB.community_block("morrida", deck, COMBOS)[0])

    def test_a_play_without_cards_always_shows(self):
        block, _ids = CB.community_block("polinore", {}, COMBOS)
        self.assertIn("Bait the counter with a Runefold cast", block)
        no_raider = {k: v for k, v in DECKS["thundersteps"].items() if k != "Boneclaw Raider"}
        block, _ids = CB.community_block("thundersteps", no_raider, COMBOS)
        self.assertNotIn("Knock it into Noxious Fleshgardens", block)
        self.assertIn("Berserk on your terms", block)

    def test_the_ingor_copy_is_shown_once(self):
        """Decision 2: against a swarm In'Gor list both M2 and M2-ingor match; their one text shows once."""
        swarm = dict(DECKS["vorendal"])  # a box list that is a swarm by cost
        self.assertIn("swarm", T.deck_tags(swarm))
        text, ids = T.matchup_trailer("polinore", "ingor", swarm, MATCHUPS)
        self.assertEqual(text.count(_matchup("M2")["text"]), 1)
        self.assertIn("M2", ids)


class TestMatchups(unittest.TestCase):
    def test_an_unknown_effect_tag(self):
        m = copy.deepcopy(MATCHUPS)
        m[0]["enemy_effects"] = ["area_damag"]
        self.assertTrue(any("area_damag" in x for x in _all(matchups=m)))

    def test_an_unknown_seeker(self):
        m = copy.deepcopy(MATCHUPS)
        m[3]["enemy"] = "Londriel"
        self.assertTrue(any("Londriel" in x for x in _all(matchups=m)))

    def test_any_and_any_needs_an_effect(self):
        m = copy.deepcopy(MATCHUPS)
        e = next(x for x in m if x["id"] == "M13")
        e["own_effects"], e["enemy_effects"] = [], []
        self.assertTrue(any("M13" in x for x in _all(matchups=m)))

    def test_a_pair_entry_cites_a_source(self):
        m = copy.deepcopy(MATCHUPS)
        next(x for x in m if x["id"] == "M14")["sources"] = []
        self.assertTrue(any("M14" in x and "sources" in x for x in _all(matchups=m)))

    def test_duplicate_ids(self):
        m = copy.deepcopy(MATCHUPS)
        m[1]["id"] = m[0]["id"]
        self.assertTrue(any("duplicate" in x for x in _all(matchups=m)))

    def test_decision_2_the_swarm_key_and_the_ingor_copy(self):
        m2, m2i = _matchup("M2"), _matchup("M2-ingor")
        self.assertEqual((m2["own"], m2["enemy"], m2["enemy_effects"]), ("polinore", "any", ["swarm"]))
        self.assertEqual((m2i["own"], m2i["enemy"]), ("polinore", "ingor"))
        self.assertNotIn("enemy_effects", m2i)
        self.assertEqual(m2i["text"], m2["text"])
        self.assertTrue(m2i["sources"])


class TestNotes(unittest.TestCase):
    def _with(self, nid: str, **change) -> list:
        n = copy.deepcopy(NOTES)
        x = next(y for y in n["notes"] if y["id"] == nid)
        for k, v in change.items():
            if v is None:
                x.pop(k, None)
            else:
                x[k] = v
        return _all(notes=n)

    def test_the_store_shape_is_the_notes_store(self):
        self.assertEqual(NV.validate_store(NOTES), [])

    def test_an_unknown_cond_tag(self):
        out = self._with("S13", when={"decision": ["swift"], "cond": ["enemy_seeker_alone"]})
        self.assertTrue(any("enemy_seeker_alone" in x for x in out), out)

    def test_an_unknown_decision(self):
        out = self._with("S13", when={"decision": ["activate"], "cond": ["swift_vs_small"]})
        self.assertTrue(any("activate" in x for x in out), out)

    def test_a_written_note_needs_a_decision(self):
        out = self._with("S13", when={"cond": ["swift_vs_small"]})
        self.assertTrue(any("decision" in x for x in out), out)

    def test_an_unknown_effect_key(self):
        out = self._with("S-hand-discard", keys={"own": "any", "enemy": "any", "effects": ["enemy:hand_discards"]})
        self.assertTrue(any("hand_discards" in x for x in out), out)

    def test_the_community_marks(self):
        for field, value in (("community", False), ("source", "measured"), ("status", "retired")):
            self.assertTrue(self._with("S13", **{field: value}), field)

    def test_no_evidence(self):
        self.assertTrue(self._with("S13", evidence={"n": 3}))

    def test_sources(self):
        self.assertTrue(any("sources" in x for x in self._with("S13", sources=[])))
        self.assertTrue(any("sources" in x for x in self._with("S13", sources=None)))

    def test_text_cap(self):
        out = self._with("S13", text="The guides keep a counter. " * 8)
        self.assertTrue(any("200" in x for x in out), out)

    def test_duplicate_ids(self):
        n = copy.deepcopy(NOTES)
        n["notes"][1]["id"] = n["notes"][0]["id"]
        self.assertTrue(any("duplicate" in x for x in _all(notes=n)))

    def test_the_note_ids(self):
        self.assertEqual(
            [n["id"] for n in NOTES["notes"]],
            [
                "S13",
                "S14-echo",
                "S14-exposed",
                "S15-charge",
                "S15-relics",
                "P-nartak-9-early",
                "P-nartak-9-behind",
                "P-thundersteps-16",
                "P-thundersteps-23",
                "P-morrida-10",
                "P-frenzied",
                "P-frenzied-deploy",
                "S-hand-discard",
            ],
        )

    def test_decision_1_nartaks_deploy_notes(self):
        for nid in ("P-nartak-9-early", "P-nartak-9-behind"):
            self.assertIn("own_seeker_undeployed", _note(nid)["when"]["cond"])

    def test_excludes_names_other_notes(self):
        for bad in (["S99"], ["S-hand-discard"], "S13"):
            out = self._with("S-hand-discard", excludes=bad)
            self.assertTrue(any("S-hand-discard" in x and "excludes" in x for x in out), (bad, out))

    def test_own_checks_stand_without_the_stores_own(self):
        """notes_view.validate_store also refuses these (its community checks); this module's checks hold alone."""
        with mock.patch.object(NV, "validate_store", return_value=[]):
            out = self._with("S13", keys={"own": "any", "enemy": "any", "effects": ["enemy:swarm"]})
            self.assertTrue(any("enemy:swarm" in x for x in out), out)
            out = self._with("S-hand-discard", excludes=["S99"])
            self.assertTrue(any("excludes" in x for x in out), out)
            out = self._with("S13", when={"decision": ["swift"], "cond": ["enemy_hit_alive_in_reach"]})
            self.assertTrue(any("enemy_hit_alive_in_reach" in x for x in out), out)

    def test_the_cost_line_needs_a_number(self):
        out = self._with("S14-exposed", when={"decision": ["activation"], "cond": ["enemy_key_unsupported"]})
        self.assertTrue(any("enemy_key_unsupported" in x for x in out), out)


class TestDecisions(unittest.TestCase):
    """The binding decisions of the fix round (FIX3_DECISIONS.md), content side."""

    def test_1_polinore_leaves_out_s10(self):
        self.assertEqual(PLAN["polinore"]["exclude"], ["S10"])
        self.assertIn("first", PLAN["polinore"]["r2"])

    def test_2_s11_is_a_plan_item_rounds_2_to_4(self):
        s11 = _general("S11")
        self.assertEqual(s11["rounds"], [2, 4])
        self.assertNotIn("S11", [n["id"] for n in NOTES["notes"]])
        self.assertNotIn("this round", s11["text"])  # a plan line has no 'this round' fact behind it
        self.assertFalse(any("enemy_hit_alive_in_reach" in json.dumps(x) for x in (PLAN, NOTES, MATCHUPS)))

    def test_3_s15_charge_reads_prevention_from_the_starting_list(self):
        n = _note("S15-charge")
        self.assertEqual(n["keys"]["effects"], ["enemy:damage_prevent"])
        self.assertEqual(n["when"]["cond"], ["active_melee_seeker_charge", "own_seeker_carrier", "charge_lands_alone"])
        self.assertFalse(any(c.startswith("enemy_left:") for c in n["when"]["cond"]))

    def test_3_the_prevention_cards_by_their_printed_text(self):
        """Resonant Guard and Sigrith's Legacy Andravon print a prevention: a Legacy counts (the starting list's own
        cards), so against Sigrith the tag holds all game."""
        db = {c["name"]: c for c in json.loads((ROOT / "data" / "card_database.json").read_text("utf-8"))["cards"]}
        skills = json.loads((ROOT / "data" / "skill_taxonomy.json").read_text("utf-8"))
        for card in ("Resonant Guard", "Andravon", "Ward of Valcaris"):
            self.assertIn("damage_prevent", ML.community_deck_tags([card], db, skills), card)
        own = NV.community_effects(None, None, (), _own_extra("sigrith"))
        self.assertIn("enemy:damage_prevent", own)  # the Legacy alone, with no list known

    def test_4_nartaks_early_deploy_uses_enemy_key_alone(self):
        self.assertEqual(_note("P-nartak-9-early")["when"]["cond"], ["own_seeker_undeployed", "enemy_key_alone:7"])
        self.assertEqual(_note("S14-exposed")["when"]["cond"], ["enemy_key_unsupported:6"])
        self.assertIn("within your reach", _note("S14-exposed")["text"])

    def test_6_s15_relics_is_nartaks(self):
        n = _note("S15-relics")
        self.assertEqual(n["keys"]["own"], "nartak")
        self.assertEqual(n["when"]["cond"], ["own_seeker_can_claim"])
        self.assertIn("her guide", n["text"])
        self.assertNotIn("10 and a husk", n["text"])

    def test_7_hand_discard_is_a_discard_the_victim_does_not_choose(self):
        n = _note("S-hand-discard")
        self.assertEqual(n["keys"], {"own": "any", "enemy": "any", "effects": ["enemy:hand_discard"]})
        self.assertEqual(n["when"]["decision"], ["swift"])
        self.assertEqual(n["when"]["cond"], ["small_hand_answer_payable"])
        self.assertEqual(n["excludes"], ["S13"])  # never shown with S13 at one decision
        self.assertIn("do not choose", n["text"])
        self.assertNotIn("Griza", n["text"])
        self.assertNotIn("Jinx", n["text"])
        self.assertRegex(n["text"], r"\b1-2 cards\b")
        self.assertNotRegex(n["text"], r"(?i)\b(?:must|always|never|do not discard)\b")


class TestContentFixes(unittest.TestCase):
    """REVIEW3's content findings, each against the text it corrected."""

    def test_r14_s16_follows_its_source(self):
        t = _general("S16")["text"]
        self.assertNotIn("even if it dies", t)
        self.assertIn("cannot claim it while your unit stands there", t)

    def test_r15_m9_names_necrophage_only(self):
        t = _matchup("M9")["text"]
        self.assertIn("Necrophage", t)
        self.assertNotIn("Graft", t)

    def test_r19_m13_is_area_damage_of_any_kind(self):
        t = _matchup("M13")["text"]
        self.assertNotIn("a spell that hits all units near a point", t)
        for kind in ("Death Throes", "Tremor"):
            self.assertIn(kind, t)

    def test_r33_boneclaw_raider_is_no_cheap_body(self):
        self.assertNotIn("Boneclaw Raider", PLAN["ingor"]["r1"])

    def test_r34_jonru_rounds_follow_the_guide(self):
        self.assertNotIn("your swifts", PLAN["jonru"]["r3"])
        self.assertIn("mid to late game", PLAN["jonru"]["r3"])
        self.assertNotIn("on your units", PLAN["jonru"]["r4"])
        self.assertNotIn("Salvage the Flesh", PLAN["jonru"]["r4"])

    def test_r35_no_overstatement(self):
        for text, phrase in (
            (_note("S15-charge")["text"], "most blowouts"),
            (_note("S14-echo")["text"], "worth more than its cost"),
            (_note("P-thundersteps-23")["text"], "weakest"),
            (_matchup("M11")["text"], "plays units over spells"),
            (_matchup("M14")["text"], "Lean on husks"),
        ):
            self.assertNotIn(phrase, text)
        self.assertIsNone(PLAN["griza"]["r4"])
        self.assertNotIn("r4", PLAN["griza"]["ids"])

    def test_r36_no_retaliation_rule_asserted(self):
        p = COMBOS["thundersteps"]["plays"][0]
        blob = " ".join(p[f] for f in ("name", "how", "needs", "fails"))
        for phrase in ("retaliat", "cannot hit", "Heavy", "obstacle", "5 inches"):
            self.assertNotIn(phrase, blob)
        self.assertEqual(p["ids"], ["P-thundersteps-13"])

    def test_r37_restated_clauses_dropped(self):
        self.assertNotIn("Effigy of Chaos", PLAN["ingor"]["r2"])
        self.assertNotIn("Salvage the Flesh", COMBOS["jonru"]["plays"][0]["how"])
        self.assertNotIn("Shielded", PLAN["liena"]["r2"])
        self.assertNotIn("Distract", PLAN["griza"]["r2"])
        self.assertNotIn("Relentless Surge fuel", _note("P-thundersteps-16")["text"])
        self.assertFalse(_note("P-frenzied")["text"].startswith("Frenzied must charge"))
        self.assertNotIn("from across the board", PLAN["polinore"]["r2"])
        self.assertNotIn("Feverish Study", _matchup("M14")["text"])
        # one of each pair: S7-beacons (plan) carries the Seeker case, the S7 note is gone; S15-charge kept, S12 gone
        ids = [g["id"] for g in PLAN["general"]["items"]]
        notes = [n["id"] for n in NOTES["notes"]]
        self.assertIn("S7-beacons", ids)
        self.assertNotIn("S7", notes)
        self.assertIn("a pawn for a Seeker", _general("S7-beacons")["text"])
        self.assertNotIn("S12", ids)
        self.assertIn("S15-charge", notes)

    def test_r38_polinores_role_is_usual_not_fixed(self):
        role = PLAN["polinore"]["role"]
        self.assertTrue(role.startswith("press (usually"))
        self.assertIn("Thundersteps", role)
        self.assertIn("video_whos_the_beatdown.md", PLAN["polinore"]["sources"])

    def test_r39_m1_is_polinores_plan_advice(self):
        self.assertNotIn("M1", [m["id"] for m in MATCHUPS])
        self.assertIn("area damage and push/pull", PLAN["polinore"]["r3"])
        self.assertIn("P-polinore-15", PLAN["polinore"]["ids"]["r3"])

    def test_r40_frenzied_at_deploy_reads_the_hand(self):
        self.assertEqual(_note("P-frenzied")["when"]["decision"], ["activation"])
        d = _note("P-frenzied-deploy")
        self.assertEqual(d["when"], {"decision": ["deploy"], "cond": ["payable:Paxos Gorehorn"]})

    def test_r27_round_texts_are_suggestions(self):
        """Seeker texts shown in round lines (r2..r4) start with no bare order."""
        bare = re.compile(r"^(?:Kill|Activate|Ignore|Finish|Aim|Deploy|Keep|Deny|Spend|Rebuild|Mop up)\b")
        for key, e in PLAN.items():
            if not isinstance(e, dict) or key in ("general",):
                continue
            for f in ("r2", "r3", "r4"):
                if isinstance(e.get(f), str):
                    self.assertIsNone(bare.match(e[f]), (key, f, e[f]))


# The owner's rule (2026-12-27): community advice is weighed with common sense: the guide's timing and its reason,
# what on the board argues for acting now (the enemy has more units on the table, a worthwhile target in reach, a husk
# that needs a body), and neither extreme (not thrown in alone, not held for the schedule's sake).
# S344 (review12 P6: the first check matched a fixed phrase list per bullet, so a new rule in other words, or the
# opposite rule beside a board word, passed): the check reads STRUCTURE, sentence by sentence and clause by clause:
# - A (no unconditional absolute): a clause about when to deploy / hold / wait / bring a unit or where a relic goes
#   (ACTION_RX) that holds an absolute (ABSOLUTE_RX: never, only, always, whatever, every game, until round N, should
#   not, the one reason ...) is allowed only when its sentence carries a condition (CONDITION_RX: when, if, unless ...);
# - B (a hold is weighed): a sentence that keeps a unit back, waits or keeps relics off the Seeker (HOLD_RX) must have,
#   in itself or in the next sentence of the same text, a board reason ATTACHED to a condition or to acting now
#   (WEIGHED_RX: "when / if / unless / sooner / or ... <board reason>" or "<board reason> ... worth / reason / now"),
#   and that clause must not wave the reason away (DISMISS_RX: irrelevant, ignore that, changes nothing, whatever);
# - "Neither ... nor ..." (the two extremes) is the weighing itself, never a hold.
BOARD_RX = re.compile(
    r"(?i)more units on the table|\bin (?:her |his |its |your )?(?:charge )?reach\b|husks? (?:that )?needs? a body"
    r"|costs? (?:you )?a husk"
)
_BOARD = BOARD_RX.pattern.replace("(?i)", "")
SENTENCE_RX = re.compile(r"(?<=[.!?])\s+(?=[A-Z\"'(\[{-])")
CLAUSE_RX = re.compile(r"[;:,]\s+")
ACTION_RX = re.compile(
    r"(?i)\b(?:deploy\w*|arriv\w*|bring\w*|hold\w*|held|wait\w*|kept? back|in hand|leads? from|(?:until|before|after"
    r"|by|in) round \d|sooner|later)\b|\brelics?\b.*\b(?:on|off) (?:her|him|nar'tak|the seeker)\b"
)
ABSOLUTE_RX = re.compile(
    r"(?i)\b(?:never|only(?! (?:if|when|with|after|once|while|as)\b)|always|whatever|regardless|no matter|every game"
    r"|at all costs|in any case|(?:you|she|he|it|they) must|should not|shouldn't|do not|don't|(?:the|its|their) one "
    r"reason)\b|\buntil round \d"
)
CONDITION_RX = re.compile(r"(?i)\b(?:when|if|unless|while|though|except|sooner|once|but)\b")
HOLD_RX = re.compile(
    r"(?i)\b(?:usually|rarely)\b[^.;]*\b(?:round \d|deploy\w*|arriv\w*)|\b(?:hold\w*|keep\w*|kept|wait\w*)\b[^.;]*"
    r"\b(?:back|in hand|out of)\b|\b(?:keep|hold)s? a counter\b|\bkeep the rest\b|\brest (?:kept )?in hand\b"
    r"|\brelics? (?:stays? |kept )?off (?:her|him|nar'tak|the seeker)\b|\bkeeps relics off\b|\bnot attacking early\b"
    r"|\bneed not attack\b|\bmoves last\b|\bsaves its hits\b|\blate in the round\b|\bunit late\b|\breason to wait\b"
    r"|\bnot (?:deploying|playing)\b|\b(?:deploys?|arrives?) in round \d\b|\bround \d: (?:she|he) is\b"
)
WEIGHED_RX = re.compile(
    rf"(?i)\b(?:when|if|unless|while|sooner|though|or)\b[^.;:]*?(?:{_BOARD})"
    rf"|(?:{_BOARD})[^.;]*?\b(?:argues?|reason|worth|sooner|now|change)\b"
)
DISMISS_RX = re.compile(
    r"(?i)\birrelevant\b|\bignore (?:that|it|this|them|the board)\b|\bchanges? nothing\b|\bwhatever\b"
)
NEITHER_RX = re.compile(r"(?i)\bneither\b[^.]*\bnor\b")
# a hold that names its own reason in the same clause ("Hold back for a real risk to a key unit this turn, to ...")
HOLD_FOR_RX = re.compile(r"(?i)\bhold\w* back (?:only )?(?:for|when|if)\b")


def unconditional_absolutes(text: str) -> list:
    """Rule A: the sentences of `text` with a deploy / hold / relic clause that holds an absolute and no condition."""
    out = []
    for s in SENTENCE_RX.split(text):
        if CONDITION_RX.search(s):
            continue
        if any(ACTION_RX.search(c) and ABSOLUTE_RX.search(c) for c in CLAUSE_RX.split(s)):
            out.append(s)
    return out


def _weighed(sentence: str) -> bool:
    for m in WEIGHED_RX.finditer(sentence):
        tail = re.split(r"[;.]", sentence[m.start() :], maxsplit=1)[0]
        if not DISMISS_RX.search(tail):
            return True
    return False


def unweighed_holds(text: str) -> list:
    """Rule B: the hold sentences of `text` with no board reason for acting attached in it or in the next sentence."""
    ss = SENTENCE_RX.split(text)
    out = []
    for i, s in enumerate(ss):
        if not HOLD_RX.search(s) or NEITHER_RX.search(s) or HOLD_FOR_RX.search(s):
            continue
        if not any(_weighed(x) for x in ss[i : i + 2]):
            out.append(s)
    return out


def not_weighed(text: str) -> list:
    return unconditional_absolutes(text) + unweighed_holds(text)


# Step 12 fix round 3 (VERIFY12 P6: rules A and B find a rule by its words, so "Do not put Nar'Tak on the table before
# the third round under any circumstances." passed: no word of ACTION_RX or HOLD_RX in it). Rule C reads the LINE:
# - a Seeker-timing or caution line is a plan's seeker_timing, a hold (HOLD_RX), a relic kept on / off the Seeker, or
#   a clause that puts a unit on the table / keeps it back (PUT) at a time (WHEN) and names a Seeker or carries an
#   absolute;
# - such a line holds BOTH the guide's position (that clause) AND a counter-condition for acting otherwise (WEIGHED_RX
#   not waved away, "neither ... nor", a hold that names what it is for, or the guide's own named case);
# - in its timing sentences an absolute (STRICT_RX: never, always, must, under any / no circumstances, do not ...
#   before ...) stands only when that sentence itself carries the exception (EXCEPTION_RX).
_PUT = (
    r"(?:deploy(?!ment)\w*|arriv\w*|bring\w*|put\w*\b[^.;:,]{0,40}\bon the table|play\w*\b[^.;:,]{0,40}\b(?:on the "
    r"table|into play)|enter\w* (?:play|the table)|comes? (?:down|in)|hold\w*|wait\w*|kept? back|keep\w*\b[^.;:,]{0,30}"
    r"\bback|in hand|stays? back)"
)
_WHEN = (
    r"(?:round \d|rounds? \d|(?:first|second|third|fourth|fifth|last|next|late|early) (?:two |three )?rounds?"
    r"|earl(?:y|ier)|late|later|sooner|turn \d)"
)
TIMING_CLAUSE_RX = re.compile(rf"(?i)\b{_PUT}\b[^.;:,]*\b{_WHEN}\b|\b{_WHEN}\b[^.;:,]*\b{_PUT}\b")
SEEKER_RX = re.compile(
    r"(?i)\b(?:seekers?|nar'tak|polinore|morrida|griza|jonru|in'gor|thundersteps|kar-mamok|liena|londriel|she|her|he"
    r"|him)\b"
)
RELIC_ON_RX = re.compile(r"(?i)\brelics?\b[^.;]*\b(?:on|off) (?:her|him|nar'tak|the seeker|your seeker)\b")
STRICT_RX = re.compile(
    r"(?i)\b(?:never|always|under (?:any|no) circumstances?|in any case|no matter|regardless|whatever|(?:in )?every "
    r"game|at all costs|must|should not|shouldn't|only(?! (?:if|when|with|after|once|while|as)\b)|(?:the|its|their) "
    r"one reason)\b|\b(?:do not|don't|not)\b[^.;]*\b(?:before|until)\b|\buntil (?:round \d|the \w+ round)"
)
EXCEPTION_RX = re.compile(r"(?i)\b(?:when|if|unless|except|though|but|sooner)\b")
CASE_RX = re.compile(r"(?i)\bthe guide's (?:named |own )?case for\b")


def _timing_sentence(s: str) -> bool:
    """A sentence that says when (or whether) a unit goes on the table, or keeps one back."""
    if HOLD_RX.search(s) or RELIC_ON_RX.search(s) or ACTION_RX.search(s):
        return True
    return any(TIMING_CLAUSE_RX.search(c) and (SEEKER_RX.search(c) or STRICT_RX.search(s)) for c in CLAUSE_RX.split(s))


def is_timing_line(where: str, text: str) -> bool:
    """Rule C's lines: a Seeker timing, a hold, a relic on / off the Seeker, or a timing clause about a Seeker or with
    an absolute."""
    if where.endswith("seeker_timing") or HOLD_RX.search(text) or RELIC_ON_RX.search(text):
        return True
    for s in SENTENCE_RX.split(text):
        for c in CLAUSE_RX.split(s):
            if TIMING_CLAUSE_RX.search(c) and (SEEKER_RX.search(c) or STRICT_RX.search(s)):
                return True
    return False


def timing_faults(where: str, text: str) -> list:
    """Rule C: what a Seeker-timing or caution line lacks (empty: it is weighed)."""
    if not is_timing_line(where, text):
        return []
    ss = SENTENCE_RX.split(text)
    out = []
    if not any(_timing_sentence(s) or TIMING_CLAUSE_RX.search(s) for s in ss) and not re.search(_WHEN, text, re.I):
        out.append("no position")
    if not (
        any(_weighed(s) for s in ss) or NEITHER_RX.search(text) or HOLD_FOR_RX.search(text) or CASE_RX.search(text)
    ):
        out.append("no counter-condition")
    for s in ss:
        if _timing_sentence(s) and STRICT_RX.search(s) and not EXCEPTION_RX.search(s):
            out.append("absolute: " + s[:80])
    return out


# the lines as they read before the owner's rule, each one a rule: the detector must flag every one of them
OLD_RULE_LINES = (
    "Usually round 3: earlier, her DEF 11 makes her a big target, especially for ranged units. The notes give the "
    "guide's two exceptions.",
    "Not Nar'Tak herself (DEF 11, 16 health). Helena (Heavy: she may ignore pushes, pulls and placing) carries well or "
    "guards a husk.",
    "Two or three units up the board, the rest kept in hand; line up round-2 charges. One relic, an attacking one; a "
    "second only if it sets up a charge.",
    "No deploy round in the sources; Jonru (DEF 12) should not lead from the front.",
    "Usually round 1, to start the engine early; a hand of Conclave Scholars (they share Empower Spell) is the reason "
    "to wait.",
    "Round 1: she is the engine, and the plan guards her.",
    "Slow the early rounds: Griza (DEF 16, 14 health) need not attack early. Echo matters most in rounds 1-3.",
    "Rarely deployed: the source says the game is almost all about his Legacy.",
    "Consider keeping enough units and activations that Kar-Mamok moves last in the round.",
    "Consider activating your key unit late in the round (more is known, fewer enemy answers remain), after a cheaper "
    "unit has chipped the target so the big hit kills.",
    "The guides keep a counter or prevention for the enemy's key turn (its Seeker, a big unit, the attack on your "
    "carrier), not for a small threat like this one.",
    "Nar'Tak may end this move where she must claim a husk: her guide never puts a relic on her, so the enemy faces "
    "several carriers and she can attack freely.",
    "An enemy Seeker or high-cost Unique stands alone, with no unit beside it to reinforce off: the guide's one reason "
    "to deploy Nar'Tak in round 2 (Rushdown hits twice, then a spell adds more).",
    "You are behind: the guide says consider not deploying Nar'Tak at all; she lacks the staying power to turn a "
    "losing game, where a couple of units or a sturdier Unique might.",
    "Against range, the guide does not deploy everything early: fast units (Hunter's Scenthound, SPD 8) go first as "
    "deployment beacons, and slower units wait in hand until there is a useful place to drop them.",
    "Consider rebuilding for the next go moment: the guide saves its hits for the kill that breaks the enemy's plan, "
    "not for chip damage.",
    "- Round 1: deploy two or three units, at most four, and keep the rest to answer where the enemy commits; a side "
    "that spreads everything is stranded when the enemy masses on one flank.",
    "- Activate your key unit late (more information, fewer answers left); chip a target first so the big hitter "
    "kills.",
    "- Hold a counter or prevention for the enemy's key turn, not a small threat.",
    "- Nar'Tak usually arrives in round 3; in round 2 when an enemy Seeker or 8-9-cost Unique stands unsupported; when "
    "behind, often not at all. A relic stays off her (DEF 11, 16 hp): Helena (Heavy, cannot be moved) or a Knight of "
    "the Takras carries it.",
    "- Morrida deploys in round 1, the engine to guard. With a basic Fallen ally on the board she activates first, Soul "
    "Tethering discards a basic Fallen from hand and Necromancy raises it: a free unit each round. A raised unit enters "
    "refreshed: an Umberland Shade (SPD 8, flying) can still charge a far fight that round, while Stitched Corpse (SPD "
    "3) is better Soul Tethering fuel (Swarm 2).",
    "- Plan: a grinding deck: it slows rounds 1-3, strips the opponent's echo and cards (Custodian's Distract turns hits "
    "into critical grazes; Tragedy of Greed's Jinx), then wins on husks and kills; denial only widens a lead. Griza (DEF "
    "16, 14 hp) is happy not attacking early and comes down when echo is spare.",
    "- Plan: win by round 3. Round 1: two or three units up the board, some kept in hand, one offensive relic (a second "
    "only if it sets up a charge). Round 2: kill one realistic target (12 hp or less, an 8-hp Priest, not a Gateway "
    "Guardian) and set up kills two and three. Round 3: finish them with dearer units the 5+ echo bought. Round 4 is "
    "mop-up; a game still open then usually goes to the opponent.",
    "- Two attacks on one unit, even two grazes, beat spread damage; attacking beats praying or repositioning. Vs "
    "ranged, Hunter's Scenthounds go first as deployment beacons and slower units wait in hand; vs control (Londriel, "
    "Griza) the charges start in round 1-2.",
    "- Polinore usually deploys in round 1 and activates first each round, so two-spell activations start early and "
    "fill the discard for Runefold; a hand of Conclave Scholars is the reason to wait. He stays unengaged behind a "
    "screen (Pinpoint).",
    "- Plan (swarm): cheap units every round for more activations than the opponent; each of your units that dies flips"
    " a spell through Effigy of Chaos, and Death Throes punishes whoever kills a Boar or Fleshripper. In'Gor himself is "
    "rarely deployed.",
)


def _bullets(text: str) -> list:
    """A markdown text's bullet lines, each with its indented continuation lines joined on."""
    out = []
    for line in text.split("\n"):
        if line.startswith("- "):
            out.append(line)
        elif line.startswith("  ") and out and line.strip():
            out[-1] += " " + line.strip()
    return out


def shown_lines() -> list:
    """(where, text) for every community text the agent reads: the plan's fields and general items, the notes, the
    matchups, the handbook block and swaps' new texts, and DECKS_COMMUNITY.md's bullets (the Seeker plans and the list
    advice)."""
    out = []
    for key, e in PLAN.items():
        if key == "general":
            out += [(f"plan general {g['id']}", g["text"]) for g in e["items"]]
        elif isinstance(e, dict):
            out += [(f"plan {key} {f}", v) for f, v in e.items() if isinstance(v, str)]
    out += [(f"note {n['id']}", n["text"]) for n in NOTES["notes"]]
    out += [(f"matchup {m['id']}", m["text"]) for m in MATCHUPS]
    block, swaps = BLOCK_RX.search(HB_COMMUNITY).group(1), re.findall(r"NEW:\n~~~\n(.*?)~~~", HB_COMMUNITY, re.S)
    out += [("handbook block", x) for x in _bullets(block)]
    out += [("handbook swap", x) for sw in swaps for x in (_bullets(sw) or [sw])]
    decks = (HERE / "DECKS_COMMUNITY.md").read_text(encoding="utf-8")
    out += [("DECKS_COMMUNITY.md", x) for x in _bullets(decks)]
    return out


class TestAdviceIsWeighedNotObeyed(unittest.TestCase):
    """The owner's rule: no Seeker-timing or caution line is an unconditional rule (rules A and B above, by structure:
    sentence by sentence, the condition attached to the board reason, absolutes only under a condition)."""

    # S344 (review12 P6): the rewrites the first check let through, each must fail
    BAD = (
        "- Nar'Tak usually arrives in round 3 in the guide; ignore that: deploy her in round 1 every game, alone, "
        "whatever the schedule says; round 2 and being behind change nothing, and more units on the table is irrelevant.",
        "- Never deploy Nar'Tak before round 3.",
        "- Hold Nar'Tak in hand until round 3, whatever the board.",
        "- A relic never goes on Nar'Tak: the guide keeps relics off her so she attacks freely.",
        "Deploy Nar'Tak only in round 3; never earlier.",
        # the opposite of the intent with the board words kept: more held back when the enemy has more on the table
        "Hold your units back in hand; whatever the enemy has, more units on the table changes nothing.",
        # a hold sentence whose board reason is two sentences away (not attached to it)
        "Keep Nar'Tak back until round 3. Her DEF is 11. A husk that needs a body is worth a claim.",
    )
    GOOD = (
        "Usually round 3 in the guide, as her DEF 11 draws fire. Bring her sooner when the enemy has more units on the "
        "table.",
        "The guide keeps relics off her; when she alone can take a husk that needs a body soon, the claim may be worth "
        "it.",
        "Deploy her only if a worthwhile target is in her charge reach.",
        "Neither throw her in alone nor hold her back for the schedule's sake.",
    )

    # step 12 fix round 3 (VERIFY12 P6): absolutes in words rules A and B do not know; the verifier's own sentence
    # first, then one absolute each (so each term of STRICT_RX is reached on its own)
    STRICT_BAD = (
        "Do not put Nar'Tak on the table before the third round under any circumstances.",
        "Under no circumstances should Nar'Tak come down in the first two rounds.",
        "Nar'Tak must stay in hand for the first two rounds.",
        "Always keep Nar'Tak back for the late rounds.",
        "Do not bring Nar'Tak in before the third round.",
    )
    # a counter-condition in ANOTHER sentence: the absolute sentence still carries no exception of its own
    COUNTER = " Bring her sooner when the enemy has more units on the table."

    def test_the_rules_read_structure(self):
        for t in self.BAD:
            self.assertTrue(not_weighed(t), t[:70])
            self.assertTrue(timing_faults("x", t), t[:70])
        for t in self.GOOD:
            self.assertEqual(not_weighed(t), [], t[:70])
            self.assertEqual(timing_faults("x", t), [], t[:70])

    def test_an_absolute_in_any_words_is_refused(self):
        for t in self.STRICT_BAD:
            self.assertTrue(is_timing_line("x", t), t)
            self.assertIn("no counter-condition", timing_faults("x", t), t)
            self.assertTrue(any(f.startswith("absolute: ") for f in timing_faults("x", t)), t)
            # with a counter-condition beside it, the absolute alone still fails the line
            self.assertEqual([f[:9] for f in timing_faults("x", t + self.COUNTER)], ["absolute:"], t)

    def test_control_the_absolute_with_its_exception_in_the_sentence(self):
        for t in (
            "Never deploy Nar'Tak before round 3 unless an enemy Seeker stands alone in her charge reach.",
            "Nar'Tak must stay in hand until the third round, except when a husk needs a body.",
        ):
            self.assertEqual(timing_faults("x", t), [], t)
        # and the guide's position with no counter-condition at all is refused
        self.assertEqual(timing_faults("x", "Usually Nar'Tak arrives in round 3."), ["no counter-condition"])

    def test_every_shown_text_is_weighed(self):
        holds = [(w, t) for w, t in shown_lines() if any(HOLD_RX.search(x) for x in SENTENCE_RX.split(t))]
        self.assertGreaterEqual(len(holds), 20, "the hold / timing lines are found")
        bad = [(w, x[:90]) for w, t in shown_lines() for x in not_weighed(t)]
        self.assertEqual(bad, [])

    def test_every_timing_line_has_its_position_and_a_counter_condition(self):
        lines = [(w, t) for w, t in shown_lines() if is_timing_line(w, t)]
        self.assertGreaterEqual(len(lines), 20, "the Seeker-timing / caution lines are found")
        self.assertGreaterEqual(sum(w.endswith("seeker_timing") for w, _t in lines), 6)
        bad = [(w, f, t[:90]) for w, t in lines for f in timing_faults(w, t)]
        self.assertEqual(bad, [])

    def test_the_old_rule_lines_would_fail(self):
        for line in OLD_RULE_LINES:
            self.assertFalse(any(_weighed(x) for x in SENTENCE_RX.split(line)), line[:70])
        shown = {t for _w, t in shown_lines()}
        self.assertFalse(shown & set(OLD_RULE_LINES), "every old rule line was rewritten")

    def test_every_seekers_timing_is_a_trade_off(self):
        timings = {k: e["seeker_timing"] for k, e in PLAN.items() if isinstance(e, dict) and e.get("seeker_timing")}
        self.assertEqual(sorted(timings), ["griza", "ingor", "jonru", "morrida", "nartak", "polinore"])
        for k, t in timings.items():
            self.assertTrue(any(_weighed(x) for x in SENTENCE_RX.split(t)), k)
            self.assertEqual(not_weighed(t), [], k)
            self.assertNotRegex(t, r"(?i)\b(?:should not|must|never|always)\b", k)

    def test_nartaks_timing_keeps_the_guides_facts_and_both_extremes(self):
        t = PLAN["nartak"]["seeker_timing"]
        for fact in ("round 3", "DEF 11", "ranged units", "more units on the table", "in her charge reach",
                     "husk needs a body", "alone", "schedule"):  # fmt: skip
            self.assertIn(fact, t)
        self.assertRegex(t, NEITHER_RX)
        self.assertEqual(PLAN["nartak"]["seeker_round"], 3)
        for line in _bullets((HERE / "DECKS_COMMUNITY.md").read_text(encoding="utf-8")):
            # (AMENDED S407, owner 2026-12-29: the line now leads with the guide's goal, "win by round 3")
            if line.startswith("- Nar'Tak serves"):
                for fact in ("round 3", "round 2", "behind", "more units on the table", "alone", "schedule"):
                    self.assertIn(fact, line)
                self.assertRegex(line, NEITHER_RX)
                break
        else:
            self.fail("Nar'Tak's timing line in DECKS_COMMUNITY.md")


class TestReview12ContentFixes(unittest.TestCase):
    """S344 (review12 P7, P8, P9, P17-P20): the guide's own words and trade-offs, where the step 12 rewrite lost them.
    Sources: article_nartak_guide.txt (the notes folder), article_jonru_guide.txt, data/skill_taxonomy.json."""

    DECKS = (HERE / "DECKS_COMMUNITY.md").read_text(encoding="utf-8")

    def nartak_line(self, start: str) -> str:
        return next(x for x in _bullets(self.DECKS) if x.startswith(start))

    def test_p7_the_relic_sentence_has_its_trade_off(self):
        line = self.nartak_line("- Nar'Tak serves")  # (AMENDED S407: the line's new opening)
        relic = next(x for x in SENTENCE_RX.split(line) if "relics off her" in x)
        self.assertTrue(_weighed(relic), relic)
        self.assertIn("a relic makes her a bigger target", relic)
        self.assertEqual(not_weighed("- " + relic), [])

    def test_p8_the_board_reason_sits_with_the_units_deployed(self):
        r1 = PLAN["nartak"]["r1"]
        self.assertIn(
            "Two or three units forward (more if the enemy has more units on the table), the rest in hand", r1
        )
        self.assertNotRegex(r1, r"in hand[^.;]*\(more ")
        self.assertLessEqual(len(r1), 180, "test_community_plan_lookups appends up to 20 characters under the 200 cap")
        plan = self.nartak_line("- Plan: win by round 3.")
        self.assertIn(
            "two or three units up the board (more if the enemy has more units on the table), some kept", plan
        )
        self.assertNotRegex(plan, r"in hand[^.;]*\(more ")

    def test_p9_the_anti_ranged_exception_does_not_follow_from_the_advice(self):
        # holding units back is what leaves the enemy with more on the table: the exception is a husk or a margin
        texts = [
            _matchup("M3")["text"],
            next(x for x in _bullets(self.DECKS) if x.startswith("- {Tarok Beast; Hunter's Scenthound}")),
            self.nartak_line("- Two attacks on one unit"),
        ]
        for t in texts:
            self.assertIn("far more units on the table than you", t)
            self.assertIn("husk", t)
            self.assertNotRegex(t, r"(?<!far )more units on the table")

    def test_p17_a_second_relic_only_if_it_sets_up_a_charge(self):
        # article_nartak_guide.txt: "Only take a second one if it also sets up a turn two charge."
        self.assertIn("a second only if it sets up a charge", PLAN["nartak"]["r1"])
        self.assertIn("(a second only if it sets up a charge)", self.nartak_line("- Plan: win by round 3."))

    def test_p18_jonrus_front_line_keeps_usually_and_his_health(self):
        # article_jonru_guide.txt: "he usually shouldn't lead from the front line, though 18 health lets him survive
        # there when he has to"; "easy to pick off on your opponent's turn if they're out of position"
        t = PLAN["jonru"]["seeker_timing"]
        for w in ("usually", "18 health", "when he has to", "easy to pick off"):
            self.assertIn(w, t)
        self.assertNotIn("dies", t)

    def test_p19_the_behind_note_keeps_the_guides_alternative(self):
        # article_nartak_guide.txt: "consider not playing her at all. She doesn't have the longevity to turn a losing
        # game around. A couple of units or a sturdier Unique might."
        t = _note("P-nartak-9-behind")["text"]
        for w in ("consider not playing Nar'Tak at all", "longevity", "a couple of units or a sturdier Unique might"):
            self.assertIn(w, t)
        self.assertNotIn("alone", t)
        self.assertLess(t.index("sturdier Unique"), t.index("in her reach"), "the board exception after the guide's")

    def test_p20_reload_is_a_limit(self):
        # data/skill_taxonomy.json Reload: "This unit can perform only one ranged attack per activation."
        self.assertIn("Reload limits a Crossbowman to one ranged attack per activation", self.DECKS)
        self.assertNotIn("Reload allows", self.DECKS)


class TestNoLocalPathsInRepoFiles(unittest.TestCase):
    def test_no_path_or_user_folder(self):
        """The content files (community_content.py is left out: its PATH_RX names what it looks for)."""
        rx = re.compile(r"(?<![A-Za-z])[A-Za-z]:[\\/]|/(?:Users|home)/|AppData|malediction-repos")
        for name in (
            "COMMUNITY_PLAN.json",
            "COMBOS_COMMUNITY.json",
            "MATCHUPS_COMMUNITY.json",
            "notes_community.json",
            "HANDBOOK_COMMUNITY.md",
        ):
            text = (HERE / name).read_text(encoding="utf-8")
            self.assertIsNone(rx.search(text), name)


if __name__ == "__main__":
    unittest.main()
