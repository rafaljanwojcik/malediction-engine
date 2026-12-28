"""S292: the handbook reply (EH.md H1) and the plan / lessons text checks (H3, G25, the Seeker-sheet line).

python -m unittest scripts.agent_bridge.tests.test_s292_handbook
"""

from __future__ import annotations

import os
import sys
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import core as C  # noqa: E402

SEEKERS = sorted(set(C.SEEKER_CARDS.values()))
# Claude Code keeps a Bash output over 30,000 characters in a file the pilot must open (H1: 155 replies of 30.4-36.1 KB).
# S332 fix round (owner ruling: content is never squeezed to fit a size limit): the handbook does not travel through a
# Bash reply in play. A two-agent game's brief carries it (eval_pairs.brief_text, read from a file), and the connector
# returns it as an MCP tool reply. Only a pilot who runs `handbook` from the command line meets the 30,000 cap, and
# then the reply is kept in a file it can read. So the bound is a guard against runaway growth, with real room.
REPLY_CAP = 40_000


class TestH1HandbookReplyFits(unittest.TestCase):
    def test_twelve_seekers(self):
        self.assertEqual(len(SEEKERS), 12)

    def test_the_full_reply_fits_for_every_seeker_and_plan_setting(self):
        # the reply a pilot gets: HANDBOOK.md (headless: live-only sections out; live: kept) + the Seeker's DECKS.md
        # section + the plan / lessons help when the seat has them. (2026-12-24) live too: S measured Jonru live with
        # the plan and the lessons at 29,101 before the short plan help
        # fix round (review lifecycle #4): with the lookups on as well (their help joins the handbook): Jonru live with
        # the plan and the lessons was 29,226
        over = []
        for lookups in (False, True):
            env = {"AGENT_BRIDGE_LOOKUPS": "1"} if lookups else {}
            with mock.patch.dict(os.environ, env):
                if not lookups:
                    os.environ.pop("AGENT_BRIDGE_LOOKUPS", None)
                for key in SEEKERS:
                    for live in (False, True):
                        for plan, lessons in ((False, False), (True, False), (False, True), (True, True)):
                            n = len(C.handbook_text(key, strategy=False, plan=plan, lessons=lessons, live=live))
                            if n >= REPLY_CAP:
                                over.append(f"{key} live={live} plan={plan} lessons={lessons} lookups={lookups}: {n}")
        self.assertEqual(over, [], "handbook replies over the cap")

    def test_the_lookups_reach_the_handbook_in_this_test(self):
        with mock.patch.dict(os.environ, {"AGENT_BRIDGE_LOOKUPS": "1"}):
            on = C.handbook_text("jonru", strategy=False, plan=True, lessons=True, live=True)
        self.assertIn(C.LOOKUPS_HELP_HEAD, on)


class TestH1LiveOnlySections(unittest.TestCase):
    HB = "# H\nintro\n\n## A\n<!-- live-only -->\n- live line\n\n## B\n- shared line\n"

    def test_headless_leaves_them_out_live_keeps_them(self):
        self.assertNotIn("live line", C._drop_live_only(self.HB, False))
        self.assertIn("shared line", C._drop_live_only(self.HB, False))
        kept = C._drop_live_only(self.HB, True)
        self.assertIn("live line", kept)
        self.assertNotIn("<!-- live-only -->", kept)

    def test_the_real_handbook_marks_are_read(self):
        hb = (HERE / "HANDBOOK.md").read_text(encoding="utf-8")
        if C.LIVE_ONLY not in hb:
            self.skipTest("HANDBOOK.md has no live-only section yet")
        self.assertNotIn(C.LIVE_ONLY, C.handbook_text("griza", strategy=False, plan=False, lessons=False, live=False))
        self.assertLess(
            len(C.handbook_text("griza", strategy=False, plan=False, lessons=False, live=False)),
            len(C.handbook_text("griza", strategy=False, plan=False, lessons=False, live=True)),
        )

    def test_a_two_seat_core_gets_the_headless_handbook(self):
        from test_core import Fake

        c = C.Core(Fake([]), two_seat=True)
        self.assertEqual(C.seat_handbook_kw(c), {"live": False})
        self.assertEqual(C.seat_handbook_kw(C.Core(Fake([]))), {})


class TestMovedSyntaxReachesThePilot(unittest.TestCase):
    """H1: the syntax blocks moved out of HANDBOOK.md are shown once, where they are needed."""

    def test_each_block_left_the_handbook_with_a_pointer(self):
        hb = (HERE / "HANDBOOK.md").read_text(encoding="utf-8")
        for block in (C.HELP_DEPLOY, C.HELP_ITEMS, C.HELP_END_ALL, C.HELP_GRANT, C.HELP_TARGETS, C.HELP_ORDERS):
            self.assertNotIn(block[:100], " ".join(hb.split()))
        # S292 fix round (C9): the deploy block now comes with the first deploy prompt of any kind (deploy_order too)
        for ptr in ("first deploy prompt", "first `deploy_equip_select` prompt", "told the first time it stops",
                    "comes with its\n  first prompt", "first target or position prompt", "the first `orders` reply"):  # fmt: skip
            self.assertIn(ptr, hb)

    def test_the_first_deploy_place_asked_line_carries_it_once(self):
        from test_core import Fake, prompt

        d1 = prompt(1, "deploy_place", [{"code": "1", "label": "place", "kind": "place", "x": 1.0, "z": 1.0}])
        c = C.Core(Fake([d1]))
        first = c._decision_text(d1)
        self.assertIn("`place near` fails", first)
        self.assertNotIn("`place near` fails", c._decision_text(dict(d1, id=2)))

    def test_the_first_orders_reply_carries_the_forms(self):
        from test_core import Fake

        c = C.Core(Fake([]))
        first = c.set_orders("absorb never")
        self.assertIn("ORDER FORMS", first)
        self.assertIn("swift <card> at quiet points", first)
        self.assertNotIn("ORDER FORMS", c.set_orders("reserve 2"))
        self.assertIn("ORDER FORMS", c.set_orders("swift fireballz carrier"))  # not understood: the forms again


class TestEndAllFormsAtItsFirstStop(unittest.TestCase):
    def test_once(self):
        from test_core import Fake, menu

        c = C.Core(Fake([]))
        c._end_all_run = lambda d, log, force, end_this: (d, "STOPPED in 'end all' at M2: it can attack")
        _, s1 = c._end_all(menu(1), [])
        _, s2 = c._end_all(menu(1), [])
        self.assertIn("`end all except M1`", s1)
        self.assertNotIn("END ALL", s2)


class TestH3SkillShortNames(unittest.TestCase):
    """011_p2: "REFUSED, nothing stored: Retribution is a card in neither deck list" for "(also triggers Retribution)"
    (Divine Retribution, Andravon's); 123_p2: "via Salvage" (Salvage the Flesh, Malwat Cauldron's)."""

    def test_a_held_skill_short_name_is_no_foreign_card(self):
        import game_plan as G

        allowed = {"Sigrith Andravos", "Andravon", "Mad Jonru, Starving Maw", "Malwat Cauldron"}
        self.assertEqual(G.foreign_cards("hits that also trigger Retribution", allowed), [])
        self.assertEqual(G.foreign_cards("Jonru heals via Salvage after a defeat", allowed), [])

    def test_control_without_the_skill_it_is_refused(self):
        import game_plan as G

        allowed = {"Polinore, Prime Archivist", "Runefold Gauntlet", "Auric Evenhand", "Will of the Forge"}
        self.assertEqual(G.foreign_cards("hits that also trigger Retribution", allowed), ["Retribution"])


class TestSheetAndLessonsLines(unittest.TestCase):
    def test_every_seeker_has_a_sheet_and_no_fallback_line(self):
        # (2026-12-24) all 12 Seekers have a sheet (COMBOS.json); the material's fallback line is gone with the sheet
        import combos

        src = (HERE / "game_plan.py").read_text(encoding="utf-8")
        self.assertNotIn("none written for it", src)
        self.assertNotIn("no combos sheet for this Seeker yet", src)
        self.assertEqual([k for k in SEEKERS if not combos.sheet(k)], [])

    def test_the_handbook_points_at_the_sheet(self):
        hb = (HERE / "HANDBOOK.md").read_text(encoding="utf-8")
        self.assertIn("Your Seeker's sheet is shown once at your first decision; `combos sheet` shows it again.", hb)
        self.assertIn("`combos sheet` shows it again", C.SHEET_HEAD)

    def test_lessons_head_says_relics_are_shared(self):
        import game_plan as G

        self.assertIn("shared relic deck", G.help_text(False, True))
        self.assertIn("shared relic deck", G.LESSONS_HELP)

    def test_the_handbook_sections_are_short_and_the_whole_text_is_one_call_away(self):
        import game_plan as G

        self.assertLess(len(G.help_text(True, True)), 560)
        self.assertIn("`plan help`", G.help_text(True, False))
        self.assertIn("`lessons help`", G.help_text(False, True))


if __name__ == "__main__":
    unittest.main()
