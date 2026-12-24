"""S292 verifier additions (V_mutation.md): connector fixes the mutation run found with no regression cover."""

from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import core as C  # noqa: E402
from core import Core, Orders  # noqa: E402
from test_core import VIEW, Fake, menu, prompt  # noqa: E402

LIVE_HEAD = "## Live TTS games"


class TestH1LiveOnlyKeptOutsideATwoSeatGame(unittest.TestCase):
    def test_the_default_handbook_keeps_the_live_sections(self):
        t = C.handbook_text("griza", strategy=False, plan=False, lessons=False)
        self.assertIn(LIVE_HEAD, t)
        self.assertNotIn(C.LIVE_ONLY, t)

    def test_the_mcp_served_file_shows_no_marker_line(self):
        import mcp_server

        t = mcp_server.handbook_file_text((HERE / "HANDBOOK.md").read_text(encoding="utf-8"))
        self.assertIn(LIVE_HEAD, t)
        self.assertNotIn(C.LIVE_ONLY, t)

    def test_a_two_agent_session_after_a_stop_gets_the_headless_handbook(self):
        from session import Session

        s = Session()
        s.core = None
        s.ended_core = None
        s.game = object()  # a two-agent game: no Core left after a stop
        self.assertNotIn(LIVE_HEAD, s._call("handbook", {"seeker": "griza"}))
        s.game = None
        self.assertIn(LIVE_HEAD, s._call("handbook", {"seeker": "griza"}), "control: no two-agent game")


class TestC3CurlyApostropheInTheLoadedLine(unittest.TestCase):
    def test_load_normalises_on_its_own(self):
        o = Orders()
        o._load(["swift Dreadheart’s Presence when any activates"])
        self.assertEqual(o.failed, set(), "the curly line was refused")


class TestC4MidPlanActivation(unittest.TestCase):
    def test_an_attack_after_an_activation_reached_mid_plan_is_not_stopped(self):
        v = json.loads(json.dumps(VIEW))
        v["me"]["closed_in"] = [
            {"id": "M2", "text": "M2: closed in: no legal move found of its SPD 6", "kind": "closed"}
        ]
        units = prompt(2, "action_select_unit", [{"code": "1", "label": "activate M1", "unit": "M1"},
                                                 {"code": "2", "label": "activate M2", "unit": "M2"}])  # fmt: skip
        ad = Fake([menu(1, unit="M1"), units, menu(3, unit="M2"), menu(99)])
        ad.view_data = v
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["end", "activate M2", "attack E1"])
        self.assertNotIn("is CLOSED IN", out)


if __name__ == "__main__":
    unittest.main()
