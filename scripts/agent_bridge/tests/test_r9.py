"""Agent bridge round 9 (review6: the information layer CUTS; flagged moves stop). Fake-adapter tests for the core's
new lines and stops, a console-backed game whose every reply is scanned for the removed lines, and console-backed
checks of the deck clock (6), the move stops (7), Overwatch on the planned step (8) and the kill plan's wording (9).

    python -m unittest discover -s scripts/agent_bridge/tests -v
"""

from __future__ import annotations

import json
import re
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from adapter import ConsoleAdapter  # noqa: E402
from core import Core  # noqa: E402
from test_core import VIEW, Fake, menu, prompt  # noqa: E402

# the lines round 9 removed; any of them in a reply is a regression (review6 (d): cut, not patched)
REMOVED = [
    re.compile(r"\bexpected\b", re.I),  # RACE "expected", threats "expected N in total", kill odds "expected"
    re.compile(r"dies this round", re.I),
    re.compile(r"GRANTED ATTACK with Overwatch"),
    re.compile(r"that is the game", re.I),
    re.compile(r"DECIDES THE GAME", re.I),
    re.compile(r"losing the deck race", re.I),
    re.compile(r"attack or you lose", re.I),
    re.compile(r"RACE THIS ROUND"),
    re.compile(r"(ENEMY|YOU) (COULD )?WINS? with one claim"),
    re.compile(r"under threat: none"),
]


def removed_in(text: str) -> list[str]:
    return [p.pattern for p in REMOVED if p.search(text)]


def view(**kw):
    v = json.loads(json.dumps(VIEW))
    v.update(kw)
    return v


class TestRound9Core(unittest.TestCase):
    def test_the_race_line_is_facts_only(self):
        race = {
            "me": {
                "mastery": 33,
                "need": 7,
                "claims": [{"husk": "husk_2", "by": ["M3"], "denied_by": ["E5 (charge on M3)"]}],
                "defeats": [{"target": "E2", "worth": 7, "by": ["M1"]}, {"target": "E4", "worth": 9, "by": []}],
            },
            "opp": {
                "mastery": 31,
                "need": 9,
                "claims": [],
                "defeats": [{"target": "M6", "worth": 9, "carrier": True, "by": ["E3"]}],
            },
        }
        ad = Fake([menu(1)])
        ad.view_data = view(race=race, me=dict(VIEW["me"], mastery=33), opp=dict(VIEW["opp"], mastery=31))
        out = Core(ad).wait_for_turn(1)
        # amended round 17 (review14a J2): the defeat lists are their own RACE DEFEATS line ("you: ... | enemy: ...")
        line = " || ".join(ln for ln in out.splitlines() if ln.startswith("RACE"))
        self.assertIn(
            "you 33/40, needs 7; end-phase claims as things stand (+10 each): husk_2 by M3 (deniable by E5 (charge on M3))",
            line,
        )
        self.assertIn(
            "enemy units worth 7+ (worth, then who can attack it this round): E2 7: M1; not attackable this round: E4",
            line,
        )
        self.assertIn("enemy 31/40, needs 9", line)
        self.assertIn("| enemy: your units", line)
        self.assertIn("your units worth 9+ (worth, then who can attack it this round): M6 9 carrier: E3", line)
        self.assertEqual(removed_in(out), [])

    def test_a_lethal_hit_says_the_totals_never_the_game(self):
        d = prompt(1, "swift_reaction", [{"code": "1", "label": "decline", "kind": "decline"}])
        d["stakes"] = {"unit": "M6", "mine": True, "hp": 2, "damage": 4, "lethal": True, "worth": 9, "decides": True}
        ad = Fake([d])
        ad.view_data = view(me=dict(VIEW["me"], mastery=33), opp=dict(VIEW["opp"], mastery=31))
        core = Core(ad)
        core.orders.set("decline swifts")
        out = core.wait_for_turn(1)
        self.assertIn("this defeat gives the enemy 9: 31 -> 40; you are on 33", out)
        self.assertEqual(ad.answers, [], "a defeat that changes the totals at 40 still wakes the agent")
        self.assertEqual(removed_in(out), [])
        d2 = prompt(2, "swift_reaction", [{"code": "1", "label": "decline", "kind": "decline"}])
        d2["stakes"] = {"unit": "E2", "mine": False, "hp": 1, "damage": 3, "lethal": True, "worth": 4, "carrier": True}
        ad2 = Fake([d2])
        ad2.view_data = view(me=dict(VIEW["me"], mastery=20), opp=dict(VIEW["opp"], mastery=25))
        out2 = Core(ad2).wait_for_turn(1)
        self.assertIn(
            "this defeat gives you 4: 20 -> 24; the enemy is on 25 and loses 10 with the relic: 25 -> 15", out2
        )

    def _clock(self, first, rnd, ini, mastery, both=None):
        ck = {
            "me": {"deck": 12, "need": 2, "short_round": 13, "earlier_after": 1},
            "opp": {"deck": 14, "need": 2, "short_round": 14, "earlier_after": 1},
            "first_short": first,
            "margin_rounds": 1,
            "both_short_round": both,
            "initiative": ini,
        }
        return view(round=rnd, me=dict(VIEW["me"], mastery=mastery), clock=ck)

    def test_the_deck_clock_line_and_its_alarm(self):
        ad = Fake([menu(1)])
        # AMENDED S319 (triage7 item 1): a deck end more than 2 rounds away is one neutral clock line, so the round is
        # moved within 2 rounds of the R13 short Refresh (was R6)
        ad.view_data = self._clock("me", 11, "player2", 20)
        out = Core(ad).wait_for_turn(1)
        self.assertIn("you deck 12, short at the R13 Refresh (R12 after 1 extra draw)", out)
        self.assertIn("you come up short first, 1 Refresh(es) before the enemy", out)
        # the alarm: short strictly first, two rounds without scoring; both short at once (round 10, owner ruling
        # 2026-11-20: more mastery wins there, equal is a draw): while this seat is not ahead, initiative aside.
        # VIEW's enemy has 5 mastery.
        for first, ini, both, mastery, fires in (
            ("me", "player2", None, 20, True),
            ("me", "player1", None, 20, True),  # strictly first: initiative does not help
            ("both", "player2", 13, 20, False),  # ahead on mastery: no alarm, without initiative too
            ("both", "player1", 13, 4, True),  # behind: the alarm, with initiative too (it decides nothing there)
            # AMENDED S163 (live drive 1, L3): level is a draw as things stand: the clock line, no alarm.
            # AMENDED round 16 (review13d H1, the 20-20 standoff): level at a shared short Refresh gets the alarm
            ("both", "player2", 13, 5, True),
            ("opp", "player2", None, 20, False),
        ):
            core = Core(Fake([menu(1), menu(2)]))
            core.adapter.view_data = self._clock(first, 9, ini, mastery, both)
            core.wait_for_turn(1)
            core.adapter.view_data = self._clock(first, 11, ini, mastery, both)
            out = core.act(["move 1,2"])
            self.assertEqual("!!! DECK:" in out, fires, (first, ini, out))
            if first == "me":
                # AMENDED round 15 (item 0): round 14 (review11d Q2 / Q3 / Q19) raises the alarm whenever the seat is
                # short first, WHATEVER it scored lately (the old "two rounds without scoring" gate is gone on
                # purpose); scoring since two rounds ago no longer silences it.
                core2 = Core(Fake([menu(1)]))
                core2.mastery_by_round = {9: 10}
                core2.adapter.view_data = self._clock(first, 11, ini, mastery, both)
                self.assertIn("!!! DECK:", core2.wait_for_turn(1))
        self.assertEqual(removed_in(out), [])

    def test_a_flagged_move_stops_before_it_is_sent_and_bang_overrides(self):
        ad = Fake([menu(1), menu(2, ap=1)])
        ad.query_reply["check_move"] = {
            "valid": True,
            "stops": ["M1 ends in the Overwatch reach of E5: 1 reaction shot (one per refreshed holder)"],
            "overwatch": ["E5 Overwatch, 1 reaction shot (ranged, +2 POW): hit 40% (dmg 6)"],
        }
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["move 5,5", "attack E1"])
        self.assertIn("STOPPED at step 1 ('move 5,5'): M1 ends in the Overwatch reach of E5", out)
        self.assertIn("OVERWATCH at the landing: E5 Overwatch, 1 reaction shot", out)
        self.assertIn("nothing was sent: M1 keeps its AP", out)
        self.assertEqual(ad.answers, [])
        out = core.act(["move 5,5!"])
        self.assertEqual(ad.answers[0][2], {"action": "move", "destination": [5.0, 1.1, 5.0]})
        self.assertIn("(OVERWATCH at the landing: E5 Overwatch", out)

    def test_the_next_attack_step_is_the_moves_melee_target(self):
        ad = Fake([menu(1)])
        core = Core(ad)
        core.wait_for_turn(1)
        core.act(["move 3,3", "attack E1"])
        self.assertIn(("check_move", {"unit": "M1", "target": [3.0, 3.0], "name": "E1"}), ad.queries)

    def test_a_flagged_toward_and_reach_step_stop_too(self):
        ad = Fake([menu(1)])
        ad.query_reply["toward"] = {
            "x": 4.0,
            "z": 4.0,
            "moved": 8,
            "stops": ['M1\'s way there is 20.6" by path, 4.0" in a straight line (more than 1.5x and 2" longer)'],
        }
        ad.query_reply["reach_point"] = {"x": 2.0, "z": 2.0, "stops": ['M1 moves only 0.2" for 1 AP']}
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["move toward E1"])
        self.assertIn('20.6" by path', out)
        self.assertEqual(ad.answers, [])
        out = core.act(["move to reach E1"])
        self.assertIn('moves only 0.2" for 1 AP', out)
        self.assertEqual(ad.answers, [])
        core.act(["move toward E1!"])
        self.assertEqual(len(ad.answers), 1)

    def test_a_charge_into_overwatch_stops_and_a_custom_place_in_hazardous_too(self):
        opts = [
            {
                "code": "1",
                "label": "charge E1",
                "kind": "charge",
                "target": "E1",
                "x": 3.0,
                "z": 3.0,
                "stops": ["M1 ends in the Overwatch reach of E2: 1 reaction shot"],
                "overwatch": ["E2 Overwatch, 1 reaction shot"],
            },
            {"code": "2", "label": "end activation", "kind": "end"},
        ]
        ad = Fake([menu(1, opts=opts)])
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["charge E1"])
        self.assertIn("Overwatch reach of E2", out)
        self.assertEqual(ad.answers, [])
        core.act(["charge E1!"])
        self.assertEqual(ad.answers[0][1], "1")
        place = [{"code": "1", "label": "place Knight", "kind": "place", "x": 9.5, "z": -0.2}]
        ad2 = Fake([prompt(1, "deploy_place", place), menu(2)])
        ad2.query_reply["check_place"] = {"hazard": 3}
        core2 = Core(ad2)
        core2.wait_for_turn(1)
        out = core2.act(["place 5,5"])
        self.assertIn("is in Hazardous terrain: 3 damage", out)
        self.assertEqual(ad2.answers, [])
        core2.act(["place 5,5!"])
        self.assertEqual(ad2.answers[0][2], {"staged_idx": 1, "position": [5.0, 5.0]})

    def _mirror(self, i, kind, mine=False):
        d = prompt(
            i,
            "swift_reaction",
            [
                {"code": "1", "label": "cast Arcane Mirroring (3)", "kind": "swift", "card": "Arcane Mirroring"},
                {"code": "2", "label": "decline", "kind": "decline"},
            ],
        )
        d["stakes"] = {"echo": 10}
        d["swift_window"] = {"kind": kind, "mine": mine or None}
        return d

    def test_swift_only_after_attacks_and_only_when_targeted(self):
        ad = Fake([self._mirror(1, "move"), self._mirror(2, "attack"), menu(3)])
        core = Core(ad)
        core.orders.set("swift arcane mirroring only after attacks")
        out = core.wait_for_turn(1)
        self.assertEqual(ad.answers[0][:2], (1, "2"), "the plain move's window is declined")
        # S180: the number counts the decisions SHOWN to this seat (the window the order declined takes none)
        self.assertIn("DECISION #1 swift_reaction", out, "an attack's window wakes the agent")
        ad2 = Fake([self._mirror(1, "spell", mine=False), self._mirror(2, "spell", mine=True), menu(3)])
        core2 = Core(ad2)
        core2.orders.set("swift arcane mirroring only when a unit of mine is targeted")
        out2 = core2.wait_for_turn(1)
        self.assertEqual(ad2.answers[0][:2], (1, "2"))
        # S180: the number counts the decisions SHOWN to this seat
        self.assertIn("DECISION #1 swift_reaction", out2)
        # a vs-order still casts, but only in the windows the only-order allows
        ad3 = Fake([self._mirror(1, "move"), self._mirror(2, "attack", mine=True), menu(3)])
        core3 = Core(ad3)
        core3.orders.set("swift arcane mirroring only after attacks; swift arcane mirroring vs any")
        core3.wait_for_turn(1)
        self.assertEqual([a[:2] for a in ad3.answers], [(1, "2"), (2, "1")])

    def test_a_plan_that_hands_the_turn_over_still_shows_the_stats_and_events_it_caused(self):
        # review6 c19: the equip changed M1's range; the reply that hands the turn over shows it
        v2 = view()
        v2["units"] = [dict(VIEW["units"][0], rng=15), VIEW["units"][1]]

        def on_answer(dec, code, value, ad):
            ad.view_data = v2
            return {"delivered": "equip", "events": ["player1 equips Hunter's Bow on Knight"], "next": {}}

        ad = Fake([menu(1)], on_answer)
        core = Core(ad, two_seat=True)
        core.wait_for_turn(1)
        out = core.act(["end"])
        self.assertIn("STATS M1 Knight spd? rng15", out)
        self.assertIn("player1 equips Hunter's Bow on Knight", out)


# --------------------------------------------------------------------------------------------- console-backed


def chunk(ad: ConsoleAdapter, src: str, timeout: float = 60.0) -> str:
    """Run a Lua chunk in the console (test set-up only, never an agent's request); its p() output."""
    n = ad._send(src)
    return ad._wait(n, timeout) or ""


def to_first_menu(core: Core, min_round: int = 2) -> None:
    for _ in range(400):
        d = core.cur or {}
        if d.get("type") == "action_choose_action" and (d.get("round") or 0) >= min_round:
            return
        core.act(["1"]) if d.get("status") == "decision" else core.wait_for_turn(30)
    raise AssertionError("no action menu reached")


class TestRound9Console(unittest.TestCase):
    """One real console game: the removed lines never come back in any reply, the clock's formula holds for both
    seats on every view, and a seeded Overwatch holder stops a move into its band (the reaction, when forced, in the
    same reply)."""

    @classmethod
    def setUpClass(cls):
        cls.ad = ConsoleAdapter(seed=3, p1="sigrith:hard", p2="liena:hard")
        cls.ad.start()
        cls.core = Core(cls.ad)
        cls.replies, cls.clock_bad, cls.clocks = [], [], 0
        cls.core.wait_for_turn(50)
        for _ in range(260):
            d = cls.core.cur or {}
            if d.get("status") == "over" or (d.get("round") or 0) > 4:
                break
            if d.get("type") == "action_choose_action" and d.get("unit_mine"):
                v = cls.ad.view(d.get("unit"))
                ck, rnd = v.get("clock") or {}, v.get("round") or 0
                for side in ("me", "opp"):
                    x = ck.get(side) or {}
                    cls.clocks += 1
                    # the engine's draw rule (phases.lua _do_refresh): R+1 .. draw 2 each; short when fewer remain
                    if x.get("short_round") != rnd + 1 + (x.get("deck") or 0) // 2:
                        cls.clock_bad.append((side, rnd, x))
                cls.replies.append(cls.core.helper("threats"))
                foe = next((u["id"] for u in v.get("units") or [] if not u.get("mine")), None)
                if foe:
                    cls.replies.append(cls.core.helper("odds", d["unit"], foe))
            cls.replies.append(cls.core.act(["1"]))
        cls.replies.append(cls.core.state("full"))

    @classmethod
    def tearDownClass(cls):
        cls.ad.stop()

    def test_6_one_clock_formula_for_both_seats(self):
        self.assertGreaterEqual(self.clocks, 4)
        self.assertEqual(self.clock_bad, [])

    def test_no_removed_line_reappears_in_any_reply(self):
        self.assertGreaterEqual(len(self.replies), 30)
        bad = [(i, removed_in(r)) for i, r in enumerate(self.replies) if removed_in(r)]
        self.assertEqual(bad, [], bad[:3] and self.replies[bad[0][0]][:3000])

    def test_7_8_a_move_into_a_seeded_overwatch_band_stops_and_bang_sends_it(self):
        core, ad = self.core, self.ad
        to_first_menu(core)
        d = core.cur
        unit = d["unit"]
        # set-up (a test fixture, never an agent's request): an enemy unit given Overwatch through the engine's own
        # grant, refreshed, standing just past a legal landing of the active unit
        out = chunk(
            ad,
            f"""
local uid = AB.uid_of("{unit}")
local u = State.units[uid]
local hid = nil
for eid, e in pairs(State.units) do
    if e.owner ~= u.owner and e.position and (e.health or 1) > 0 and not hid then hid = eid end
end
EffectRegistry.grant_skill(hid, {{ skill_name = "Overwatch", source_id = "test_r9_ow", level = 2 }})
State.units[hid].exhausted = false
local ux, uz = u.position[1], u.position[3]
local rm, rh = Movement.base_radius_of(uid), Movement.base_radius_of(hid)
local found = nil
for k = 0, 15 do
    local a = 2 * math.pi * k / 16
    for _, dd in ipairs({{ 2, 3 }}) do
        if not found then
            local dest = {{ ux + math.cos(a) * Movement.to_tts(dd), 1.1, uz + math.sin(a) * Movement.to_tts(dd) }}
            local hp = {{ dest[1] + math.cos(a) * Movement.to_tts(rm + rh + 0.5), 1.1,
                dest[3] + math.sin(a) * Movement.to_tts(rm + rh + 0.5) }}
            local old = State.units[hid].position
            State.units[hid].position = hp
            local ok = math.abs(hp[1]) < 14 and math.abs(hp[3]) < 14
                and not Movement.position_blocked_by_model(hp, rh, {{ [hid] = true }})
                and Movement.validate_move(uid, dest).valid
            if ok then found = dest else State.units[hid].position = old end
        end
    end
end
Engagement.update()
p(GAME_REF.json({{ holder = AB.code(hid), x = found and found[1], z = found and found[3] }}))
""",
        )
        info = json.loads(out.strip().splitlines()[-1])
        if info.get("x") is None:
            self.skipTest("no legal landing next to a free spot for the holder in this position")
        x, z = round(info["x"], 2), round(info["z"], 2)
        q = ad.query("check_move", unit=unit, target=[x, z])
        self.assertTrue(any("Overwatch reach of " + info["holder"] in s for s in q.get("stops") or []), q)
        before = core.cur["id"]
        r = core.act([f"move {x},{z}"])
        self.assertIn("STOPPED at step 1", r)
        self.assertIn("Overwatch reach of " + info["holder"], r)
        self.assertEqual(core.cur["id"], before, "nothing was sent")
        r = core.act([f"move {x},{z}!"])
        self.assertIn("OVERWATCH at the landing", r)
        # the reaction is resolved before this reply returns (the bot seat answers its overwatch prompt): its line or
        # the unit's next menu is here, not in a later wait
        self.assertTrue("[OPP] overwatch" in r or "DECISION #" in r or "GAME OVER" in r, r[-1500:])

    def test_9_kill_plan_says_what_its_figures_count(self):
        core, ad = self.core, self.ad
        to_first_menu(core)
        v = ad.view(core.cur.get("unit"))
        enemy = next(u["id"] for u in v.get("units") or [] if not u.get("mine"))
        text = core.helper("kill_plan", enemy)
        if "none of your units can attack it this round" in text:
            # round 13b (amended): the Lua side's empty plan is one line (no NOT COUNTED notes), and the live option
            # order changed which enemy is first here; the figures' notes exist only for a plan with an attacker
            self.assertNotIn("NOT COUNTED", text)
            return
        self.assertIn("NOT COUNTED in the cumulative kill: heals between the plan's activations", text)
        if "cumulative kill" in text and " 1. " in text:
            self.assertIn("expected damage is capped at the target's health", text)

    def test_12_a_headless_deck_takes_the_bottom_placement(self):
        out = chunk(
            self.ad,
            """
local deck = State.players.player1.deck
local top, n = deck[1], #deck
local okm, did = pcall(Bridge.move_deck_top_to_bottom, "player1")
p(GAME_REF.json({ did = okm and did == true, n = n, top = top }))
""",
        )
        info = json.loads(out.strip().splitlines()[-1])
        self.assertTrue(info["did"], "the console has no physical deck: the reorder counts as done")


if __name__ == "__main__":
    unittest.main()
