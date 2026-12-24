"""Faults7 triage, group 3 (scripts/cache/.../faults7/triage.md): the deck guide and handbook lines the pilots named.

- #3 (with core.py's matcher): the AP skill lines said "Pray 3 (1 AP; ...)", a name `skill Pray 3` did not match;
  the guide names the skill as the menu does, its level apart: "Pray (level 3; 1 AP; ...)".
- #24: Death Undone's "(the enemy keeps the mastery: unverified)": rules 11 gains the mastery at the defeat and the
  card ("Return an ally that has been defeated this activation from a discard pile to its owner's hand") says
  nothing of it.
- #27: the engine's Rush of Salvation line keeps the "absorbs N damage for <card> (" head core.ABSORB_FOR reads.
- Gaps 30, 32, 34, 59, 62, 63 and the two-target line for #7: one line each, where the topic already is.
- Naming: the bot in the harness is the built-in Normal bot (code key `hard`); Hard is the chat agent through the connector.

python -m unittest scripts.agent_bridge.tests.test_faults7_docs
"""

from __future__ import annotations

import re
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
ROOT = HERE.parents[1]
sys.path.insert(0, str(HERE))
import core as C  # noqa: E402
import decks  # noqa: E402

DECKS_MD = (HERE / "DECKS.md").read_text(encoding="utf-8")
HANDBOOK = (HERE / "HANDBOOK.md").read_text(encoding="utf-8")


def flat(text: str) -> str:
    return " ".join(text.split())


def guide_of(seeker: str) -> str:
    return DECKS_MD.split(f"## {seeker}\n", 1)[1].split("\n## ", 1)[0]


class TestDeckGuide(unittest.TestCase):
    def test_3_ap_skills_named_as_the_menu_names_them(self):
        self.assertNotIn("- Pray 3 (", DECKS_MD)
        self.assertIn("- Pray (level 3; 1 AP; Primal Totem): ", DECKS_MD)
        self.assertIn("- Pray (level 4; 1 AP; Sacred Prayerbook): ", DECKS_MD)
        # no AP skill line anywhere names a skill with its level glued on
        ap_lines = [ln for ln in DECKS_MD.splitlines() if re.match(r"^- [^(]+ \((?:level \d+; )?\d AP; ", ln)]
        self.assertGreater(len(ap_lines), 20)
        for ln in ap_lines:
            self.assertIsNone(re.match(r"^- [^(]* \d+ \(", ln), ln)
        # the coaching note still follows a levelled skill
        pray = next(ln for ln in ap_lines if ln.startswith("- Pray (level 3; 1 AP; Primal Totem)"))
        self.assertIn("When: " + decks.AP_WHEN["Pray"], pray)

    def test_24_death_undone_mastery_is_stated(self):
        ln = flat(" ".join(c for c in decks.COMBOS["londriel"] if c.startswith("Death Undone")))
        self.assertNotIn("unverified", ln)
        self.assertIn("the enemy keeps the mastery, gained at the defeat: rules 11", ln)
        self.assertIn("the enemy keeps the mastery, gained at the defeat: rules 11", flat(DECKS_MD))

    def test_gap59_spirit_master_line(self):
        ln = flat(next(c for c in decks.COMBOS["griza"] if c.startswith("Spirit Master")))
        for s in ("the target already in its melee reach by Griza's abilities (not its own Reach)",
                  "an extra action: the Spirit still activates"):  # fmt: skip
            self.assertIn(s, ln)
        self.assertIn("(not its own Reach)", flat(guide_of("griza")))

    def test_gap32_auric_deck_clock(self):
        g = flat(guide_of("auric"))
        self.assertIn("Deck clock: each Hammerhaft draw and the item Call to Arms finds take a card off your deck", g)
        self.assertIn("Auric can run short first, and the side short first loses.", g)

    def test_decks_md_within_its_cap(self):
        # test_r16's cap: the S279 lines were paid for by dropping two lines that restated AP skill lines. S288: +32
        # bytes (39525 -> 39557) for the December 2026 errata card texts (Price of Devotion, Disembody, Heartstab
        # Blast), which the guide prints as the cards read.
        self.assertLessEqual(len(DECKS_MD.encode("utf-8")), 39557)

    def test_decks_md_is_the_generated_file(self):
        out = ["# Seeker deck guides", "", decks.HEADER, ""]
        for seeker, deck in sorted(decks.TAGS["decks"].items()):
            out.append(decks.guide(seeker, deck))
            out.append("")
        self.assertEqual("\n".join(out), DECKS_MD)


class TestHandbook(unittest.TestCase):
    def test_naming_the_harness_bot(self):
        self.assertNotIn("Hard bot", HANDBOOK)
        self.assertIn("(or the built-in Normal bot in the harness)", HANDBOOK)
        self.assertIn("the built-in bot answers that one decision for you", HANDBOOK)

    def test_gap30_items_in_the_deploy_phase(self):
        # rules 2.4 / 4.2; FAQ: Call to Arms "Can this spell equip an item to a unit that is engaged? A: No.", Barter
        # "A: Yes."
        # (review P14: "Call to Arms too" read as "Call to Arms is Deploy-only")
        self.assertIn(
            "Items: Deploy phase, on a unit deployed now or an unengaged one. Call to Arms also needs an unengaged "
            "bearer; Barter may equip an engaged one.",
            flat(C.HELP_ITEMS),  # S292 (H1): shown with the first deploy_equip_select prompt
        )

    def test_gap34_decaying(self):
        self.assertIn("no pass: ending it at once spends its activation", flat(HANDBOOK))
        self.assertIn("Decaying 2 kills a unit at 2 hp or less as it activates", flat(HANDBOOK))

    def test_gap62_charge_range(self):
        # rules 6.4: "able to get in melee reach with 2x [SPD]" (rim up to 2x SPD + melee reach), LoS, traced line
        self.assertIn(
            "A charge (2 AP): a straight line to an enemy in sight, rim up to 2x SPD + melee reach away; one melee "
            "attack.",
            flat(HANDBOOK),
        )

    def test_gap63_exposure_stop_only_when_worse(self):
        # agent_view.lua AB.exposure_stop: a part stops only above the same part where the unit stands
        self.assertIn(
            "land where the summed `EXPOSURE` can defeat the unit and is worse than where it stands (once per unit per "
            "round, later a line)",
            flat(HANDBOOK),
        )

    def test_handbook_budget(self):
        self.assertLessEqual(len(HANDBOOK.encode("utf-8")), 28450)

    def test_fault7_two_target_casts(self):
        self.assertIn(
            'a two-target card takes both in its order (`"cast Rebounding Throw on M2, E1"`)',
            flat(HANDBOOK),
        )
        # the form is one the step parser reads as two targets
        m = C.CAST_STEP.match("cast Rebounding Throw on M2, E1")
        self.assertEqual(["M2", "E1"], C.step_targets(C.step_target(m)))

    def test_fault7_two_target_form_answers_both_prompts(self):
        # review P13: the handbook's one-step form answers Rebounding Throw's two one-target prompts (the thrower ally,
        # then the enemy: lua/effects/spells.lua), one unit each, in order (each prompt takes one target)
        sys.path.insert(0, str(HERE / "tests"))
        from test_core import Fake, menu, prompt

        mn = menu(1, opts=[{"code": "2", "label": "cast Rebounding Throw [0AP] [2 echo]", "kind": "spell",
                            "card": "Rebounding Throw"}, {"code": "4", "label": "end activation", "kind": "end"}])  # fmt: skip
        ally = prompt(2, "action_select_spell_target", [{"code": "1", "label": "target M2 (Auric Evenhand)", "target": "M2"},
                                                        {"code": "2", "label": "cancel"}])  # fmt: skip
        enemy = prompt(3, "action_select_spell_target", [{"code": "3", "label": "target E1 (Raider)", "target": "E1"},
                                                         {"code": "4", "label": "cancel"}])  # fmt: skip
        ad = Fake([mn, ally, enemy, menu(99)])
        c = C.Core(ad)
        c.wait_for_turn(1)
        c.act(["cast Rebounding Throw on M2, E1"])
        self.assertEqual([a[:3] for a in ad.answers], [(1, "2", None), (2, "1", None), (3, "3", None)])


class TestRushLineStillRead(unittest.TestCase):
    """#27: the engine line gained its reductions note; core.ABSORB_FOR still finds the defender in it."""

    PHRASE = "(Rush of Salvation; the figure before its own reductions, such as Resistance)"

    def test_engine_sources_carry_the_phrase(self):
        for rel in ("lua/actions.lua", "lua/effects/spells.lua"):
            src = (ROOT / rel).read_text(encoding="utf-8")
            joined = re.sub(r'"\s*\.\.\s*"', "", re.sub(r'"\s*\n\s*\.\.\s*"', "", src))
            self.assertIn("absorbs %d damage for %s " + self.PHRASE, joined, rel)
            self.assertNotIn('(Rush of Salvation)",', src, rel)

    def test_core_reads_the_defender(self):
        line = "Blue Barrow Defiler absorbs 4 damage for Griza, Lingering Wound " + self.PHRASE
        m = C.Core.ABSORB_FOR.search(line)
        self.assertIsNotNone(m)
        self.assertEqual("Griza, Lingering Wound", m.group(2))


if __name__ == "__main__":
    unittest.main()
