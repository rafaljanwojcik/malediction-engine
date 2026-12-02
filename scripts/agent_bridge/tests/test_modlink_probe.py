"""S173: the mod-link regression probe (docs/dev/agent_bridge.md "Mod-link fixes (LD2) and the mod-link probe").

The MOD's link Lua (lua/agent_link.lua, lua/agent_view.lua, the remote seat of lua/bot.lua) in the headless engine
(scripts/agent_bridge/modlink_host.lua), talking real HTTP to the bridge's ModServer (http_adapter.py) on a free port,
with the agent's Session / Core on the other end: a scripted game through pairing, setup (terrain and husks at typed
points, the mulligan, the bid and the zone choice), deploy (typed points, 'place near', a listed reinforcement point),
moves to typed points and by path, bare option numbers, and a reconnect (the mod's link reloaded, paired again, the
waiting decision re-sent). The same scripted pilot then plays a console game (the console transport), and every
command class it carried out there is carried out through the link too.

Skipped unless AGENT_BRIDGE_CONSOLE=1 (two games, a few minutes).

    AGENT_BRIDGE_CONSOLE=1 python -m unittest scripts.agent_bridge.tests.test_modlink_probe -v
"""

from __future__ import annotations

import os
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from modlink_probe import ModLinkProbe, Pilot, decision_of  # noqa: E402

SEED = 3
# the refusals live drive 2 saw (LD2-1, LD2-2): never again through the link
LINK_REFUSALS = ("moves a piece on the table", "this step takes an option code", "reraised")
CLASSES = ("terrain_point", "husk_point", "place_point", "place_near", "ring_code", "move_point", "move_toward")


@unittest.skipUnless(os.environ.get("AGENT_BRIDGE_CONSOLE") == "1", "probe games: set AGENT_BRIDGE_CONSOLE=1")
class TestModLinkProbe(unittest.TestCase):
    probe: ModLinkProbe
    pilot: Pilot
    reconnect: dict

    @classmethod
    def setUpClass(cls):
        cls.probe = ModLinkProbe(seed=SEED)
        cls.reconnect = {}
        probe = cls.probe

        def hook(pilot, txt):
            if cls.reconnect or pilot.round < 2:
                return None
            did, ty = decision_of(txt)
            if ty != "action_choose_action":
                return None
            rec = cls.reconnect
            rec["old_id"] = did
            probe.reload()
            rec["unpaired"] = probe.wait_until(lambda s: (s.get("link") or {}).get("state") == "unpaired", 20)
            rec["code_reply"] = pilot.say("pair")
            probe.op({"op": "pair", "code": probe.adapter.pairing.code})
            rec["hello"] = probe.wait_until(lambda s: (s.get("link") or {}).get("hello_done"), 30)
            out = pilot.say("wait_for_turn", {"timeout_s": 30})
            rec["reply"] = out
            rec["new_id"] = decision_of(out)[0]
            return out

        try:
            probe.start()
            probe.pair()
            cls.pilot = Pilot(probe.call, max_round=3, hook=hook)
            cls.pilot.run()
            cls.first = cls.pilot.texts[0]
            cls.events = "\n".join(cls.pilot.texts)
            cls.board = probe.eval(
                "local out = {} for uid, u in pairs(State.units) do if u.owner == 'player2' then "
                "out[#out + 1] = { card = u.card_name, x = u.position[1] or u.position.x, "
                "z = u.position[3] or u.position.z, guid = u.guid } end end return out"
            )
        except Exception:
            probe.stop()
            raise

    @classmethod
    def tearDownClass(cls):
        cls.probe.stop()

    def test_pairing_and_the_first_decision(self):
        self.assertIn("the TTS mod connected", self.first)
        self.assertIn("DECISION #", self.first)

    def test_both_terrain_order_rolls_are_events(self):
        # LD2-6 (the bot rolls both here; the human's die waiter is spec/s173_modlink_fixes_spec.lua's)
        self.assertRegex(self.first, r"player1 \(Red \(enemy\)\) rolled \d+ for terrain order")
        self.assertRegex(self.first, r"player2 \(Blue \(you\)\) rolled \d+ for terrain order")

    def test_every_command_class_is_carried_out_through_the_link(self):
        by = self.pilot.by_class()
        for cls in CLASSES:
            rows = by.get(cls) or []
            self.assertTrue(rows, f"{cls}: never tried ({sorted(by)})")
            self.assertTrue(any(r["ok"] for r in rows), f"{cls}: never carried out: {rows[:2]}")

    def test_no_link_refusal_of_live_drive_2(self):
        for r in self.pilot.rows:
            for w in LINK_REFUSALS:
                self.assertNotIn(w, r["head"], r)

    def test_typed_deploy_points_land_where_typed_with_a_standee(self):
        rows = [r for r in self.pilot.rows if r["cls"] == "place_point" and r["ok"]]
        self.assertTrue(rows)
        landed = {(round(u["x"], 1), round(u["z"], 1)) for u in self.board or []}
        for r in rows:
            x, z = (float(n) for n in r["cmd"].rsplit(" ", 1)[1].split(","))
            near = any(abs(lx - x) < 0.15 and abs(lz - z) < 0.15 for lx, lz in landed)
            moved = "M" in r["head"]  # it may have moved since (a later activation)
            self.assertTrue(near or moved, (r["cmd"], landed))
        # the mod's door carried a pool standee for every deployed unit (never a logical-only unit)
        for u in self.board or []:
            self.assertFalse(str(u["guid"]).startswith("guid_"), u)

    def test_bare_numbers_at_shown_prompts(self):
        bare = [r for r in self.pilot.rows if r["cls"] in ("bare", "trigger_bare")]
        self.assertTrue(bare)
        self.assertTrue(all(r["ok"] for r in bare if "names a position" not in r["head"]))

    def test_the_bid_winner_is_asked(self):
        types = [r["type"] for r in self.pilot.rows]
        self.assertIn("setup_bid", types)
        # seed 3: Blue wins the setup bid and is asked for the zone or the initiative, then the corner
        self.assertIn("setup_bid_choice", types)

    def test_a_reconnect_re_sends_the_waiting_decision(self):
        rec = self.reconnect
        self.assertTrue(rec, "the reconnect step never ran")
        self.assertTrue(rec["unpaired"])
        self.assertIn("PAIRING CODE", rec["code_reply"])
        self.assertTrue(rec["hello"])
        self.assertIn("RECONNECTED", rec["reply"])
        self.assertIsNotNone(rec["new_id"], rec["reply"][-500:])
        self.assertGreater(rec["new_id"], rec["old_id"])
        # the re-sent decision is answered through the new link (a bridge stop of the pilot's move may come first)
        after = [r for r in self.pilot.rows if r["id"] == rec["new_id"]]
        self.assertTrue(any(r["ok"] for r in after), after)


@unittest.skipUnless(os.environ.get("AGENT_BRIDGE_CONSOLE") == "1", "probe games: set AGENT_BRIDGE_CONSOLE=1")
class TestSameCommandsOnTheConsole(unittest.TestCase):
    """The same scripted pilot on the console transport: what it carries out there, the link carries out too."""

    def test_console_classes_are_link_classes(self):
        from session import Session

        s = Session(workdir=tempfile.mkdtemp(prefix="modlink_console_"))
        try:
            s.start_game(me="player2", my_seeker="thundersteps", bot_seeker="sigrith", seed=SEED)
            console = Pilot(s.call, max_round=3).run()
        finally:
            if s.core is not None:
                s.core.stop()
        probe = ModLinkProbe(seed=SEED)
        try:
            probe.start()
            probe.pair()
            link = Pilot(probe.call, max_round=3).run()
        finally:
            probe.stop()
        c_ok = {r["cls"] for r in console.rows if r["ok"]}
        l_ok = {r["cls"] for r in link.rows if r["ok"]}
        tried = {r["cls"] for r in link.rows}
        self.assertTrue(set(CLASSES) & c_ok, console.rows[:5])
        missing = sorted((c_ok & tried) - l_ok)
        self.assertEqual(missing, [], [r for r in link.rows if r["cls"] in missing][:3])


if __name__ == "__main__":
    unittest.main()
