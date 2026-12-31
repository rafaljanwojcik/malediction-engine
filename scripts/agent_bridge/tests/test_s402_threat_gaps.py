"""S402: the threat and race figures' gaps from planeval15 wave 1 (me-games15 scripts/cache/planeval15: REPORT_w1.md,
reports/NNN_playerK.md, games/NNN_*/agent_trail_playerK.jsonl). Each test is built from the reply text of the game that
showed the gap.

    python -m unittest scripts.agent_bridge.tests.test_s402_threat_gaps
"""

from __future__ import annotations

import copy
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from core import Core  # noqa: E402
from test_core import VIEW, Fake, menu, prompt  # noqa: E402


class TestEchoLineNamesTheCardCast(unittest.TestCase):
    """008 p1 (rows 201 / 258): 'runefold Telekinesis' (row 201) left its Runefold price noted; the later cast of
    Telekinesis from HAND (row 258, the card back through Molech's Augury) read "ECHO 20 -> 17 (spent 3: Telekinesis
    from your discard (price 4: 3 printed + 1 Runefold Acquisition))". 004 p1 the same with Liastrum Stride's price on a
    Telekinesis cast."""

    def test_a_cast_from_hand_never_gets_an_older_runefold_price(self):
        rf = {"code": "3", "label": "runefold (from your discard: Telekinesis 4)", "kind": "legacy"}
        tk = {"code": "2", "label": "cast Telekinesis", "kind": "spell", "card": "Telekinesis"}
        end = {"code": "4", "label": "end activation", "kind": "end"}
        pick = prompt(
            2,
            "runefold_pick",
            [
                {"code": "1", "label": "Telekinesis (4 echo)", "card": "Telekinesis"},
                {"code": "2", "label": "decline"},
            ],
        )

        def on_answer(dec, code, value, ad):
            if dec and dec.get("type") == "runefold_pick":
                # the enemy's Expropriate cancelled it (008 p2: "Expropriate cancelled the enemy's Telekinesis"): no
                # echo spent by this seat that the ECHO line could itemise from the Runefold price
                return {
                    "delivered": code,
                    "events": ["[spell] Red casts Telekinesis (channel)", "[spell] Telekinesis is cancelled."],
                    "next": ad.queue[0] if ad.queue else {"status": "waiting"},
                }
            if dec and dec.get("id") == 3 and str(code) == "2":
                v = copy.deepcopy(ad.view_data)
                v["me"]["echo"] = 17
                ad.view_data = v
                return {
                    "delivered": code,
                    "events": ["[spell] Red casts Telekinesis (channel)"],
                    "next": ad.queue[1] if len(ad.queue) > 1 else {"status": "waiting"},
                }
            return None

        ad = Fake(
            [menu(1, opts=[tk, rf, end]), pick, menu(3, opts=[tk, end]), menu(4, opts=[end])], on_answer=on_answer
        )
        v = copy.deepcopy(VIEW)
        v["me"]["echo"] = 20
        v["me"]["hand"] = [{"card": "Telekinesis", "type": "channel", "cost": 3}]
        ad.view_data = v
        core = Core(ad)
        core.wait_for_turn(1)
        core.act(["runefold Telekinesis"])
        out = core.act(["cast Telekinesis"])
        self.assertIn("ECHO 20 -> 17 (spent 3", out)
        self.assertNotIn("from your discard (price", out)


class TestRaceNeedToPass(unittest.TestCase):
    """001 p1 (row 121, R4): "RACE (...): you 16/40, needs 25 | enemy 40/40, at 40 or more" -- the pilot read 40 - 16 =
    24 as a miscount; the need is to pass the enemy's 40 (40 or more AND strictly ahead)."""

    def test_the_need_to_pass_is_said(self):
        rc = {"me": {"mastery": 16, "need": 25}, "opp": {"mastery": 40, "need": 0}}
        out = Core._race_line(rc, {"mastery": 16}, {"mastery": 40}, 40)
        self.assertIn("you 16/40, needs 25 (to pass the enemy's 40: 40 or more and strictly ahead)", out)

    def test_a_plain_need_has_no_clause(self):
        rc = {"me": {"mastery": 10, "need": 30}, "opp": {"mastery": 10, "need": 30}}
        out = Core._race_line(rc, {"mastery": 10}, {"mastery": 10}, 40)
        self.assertIn("you 10/40, needs 30 |", out)
        self.assertNotIn("to pass", out)


class TestLobotomyIfOrderAtOwnActivation(unittest.TestCase):
    """008 p2 (rows 97, 407-412): with 'swift lobotomy if lethal | carrier | seeker' set, every own activation's
    Lobotomy window was declined ("your own unit's activation is declined"); at M9's activation beside E9
    (Spellbound Bahig'udjin, Protection 2: "kill 0% while E9 absorbs") the pilot had to 'orders clear' to cast it."""

    ORDER = "swift lobotomy if lethal | carrier | seeker"

    def _core(self, e9_skills: str):
        from test_s292_orders import core

        c = core(self.ORDER)
        c.orders.units = {
            "M9": {"id": "M9", "mine": True, "skills": "Graft"},
            "E9": {"id": "E9", "mine": False, "skills": e9_skills},
            "E7": {"id": "E7", "mine": False, "skills": "Essence Binder 3, Melee Expert 2, Pull 4"},
        }
        return c

    def test_a_protection_target_wakes_you(self):
        from test_s292_orders import window

        r = self._core("Protection 2").orders.apply(window(True, id="M9", unit="M9", can_attack=["E9", "E7"]))
        self.assertIsNone(r)

    def test_nothing_to_strip_is_still_declined(self):
        from test_s292_orders import window

        r = self._core("").orders.apply(window(True, id="M9", unit="M9", can_attack=["E9", "E7"]))
        self.assertIsNotNone(r)
        self.assertEqual(r[0], "2")


SURGE_INFO = (
    'RELENTLESS SURGE: no enemy M3 cannot attack now comes into its reach with the 3" move, nor by a charge or a move '
    "and an attack after it"
)


def surge_prompt():
    d = prompt(
        37,
        "relentless_surge",
        [
            {"code": "1", "label": 'discard Paxos Gorehorn (3) for a move of up to 3"', "kind": "discard"},
            {"code": "4", "label": "decline", "kind": "decline"},
        ],
    )
    d.update(unit="M3", info=SURGE_INFO)
    return d


class TestSurgeDefaultKeepsAHuskInReach(unittest.TestCase):
    """000 p1 (rows 101-106, R2): M3 Cabra Mauler (SPD 6, at (-7.8,1.1)) had its Surge declined for it; `reach M3` then
    read "husk_4 12.7\": ... an enemy is within 1\" of husk_4 now" -- 0.7\" past its two moves, inside them with the 3\"
    Surge (the denial of E2's claim)."""

    def _core(self, husk):
        core = Core(Fake([]))
        v = copy.deepcopy(VIEW)
        v["units"] = [
            {"id": "M3", "card": "Cabra Mauler", "mine": True, "hp": 17, "max_hp": 17, "x": -7.8, "z": 1.1, "spd": 6},
            {"id": "E2", "card": "Chimer Fleshgrafter", "mine": False, "hp": 6, "max_hp": 10, "x": -0.5, "z": 14.4},
        ]
        v["husks"] = [husk]
        core.view_now = v
        return core

    def test_a_husk_past_its_moves_but_inside_the_surge_is_not_declined(self):
        # S411 (fault 6): the game side says it (lua/agent_view.lua AB.surge_husks, the INFO's tail); the connector's
        # straight-line band is gone (it woke the seat at husks its own moves reach)
        core = self._core({"id": "husk_4", "x": -2, "z": 14})
        d = surge_prompt()
        d["info"] = (
            SURGE_INFO + '; its 3" move brings husk_4 into claim range this round, to claim or to deny, where its own '
            'moves do not reach: husk_4 (0.7" short of claim range after its own moves)'
        )
        self.assertIsNone(core._surge_default(d))

    def test_a_husk_in_the_old_band_its_moves_reach_is_declined(self):
        # S411 (fault 6, 2026-12-30 game R1: M3 at (-13.7,-10.4), SPD 6, husk_1 at (-5,-1) 12.8" off: its own two
        # moves reach claim range, so the INFO carries no husk tail and the Surge opens nothing)
        core = self._core({"id": "husk_1", "x": -5, "z": -1})
        core.view_now["units"][0].update(x=-13.7, z=-10.4)
        r = core._surge_default(surge_prompt())
        self.assertIsNotNone(r)
        self.assertEqual(r[0], "4")

    def test_a_far_husk_is_still_declined(self):
        core = self._core({"id": "husk_4", "x": 20, "z": 20})
        r = core._surge_default(surge_prompt())
        self.assertIsNotNone(r)
        self.assertEqual(r[0], "4")


HAZ_M1 = (
    "Hazardous: 3 damage from starting this activation on it, dealt after the activation-start triggers before it "
    "(Relentless Surge and its move included); moving off does not avoid it, and that piece does not hit it again this "
    "activation (hp 1: LETHAL)"
)


class TestHazardousDeathInGainsAndBestShots(unittest.TestCase):
    """000 p1 (row 133, R2): M1 Tarok Beast at hp 1, ACTIVE on Hazardous 3 (its trait above), and the same reply read
    "GAINS ...: M1 (active) attack E2 (melee x2): kill 100%" and "BEST SHOTS ...: M1 attack E2 (melee x2): hit 55% an
    attack, mean 2 dmg, kill 100%"; M1 died as the activation-start damage resolved. R3 M5 the same ("kill 75%")
    with "on activation: Hazardous 3 (hp 1 -> DEFEATED: +2 to the enemy)"."""

    SHOT = {
        "unit": "M1",
        "target": "E2",
        "kind": "melee",
        "n": 2,
        "via": "now",
        "hit": 55,
        "mean": 2,
        "kill": 100,
        "worth": 5,
        "ev": 5,
    }

    def view(self, trait, **u):
        return {
            "units": [
                dict({"id": "M1", "card": "Tarok Beast", "mine": True, "hp": 1, "max_hp": 10, "traits": [trait]}, **u),
                {"id": "E2", "card": "Chimer Fleshgrafter", "mine": False, "hp": 6, "max_hp": 10},
            ]
        }

    def test_the_rows_say_the_attack_cannot_happen(self):
        dies = Core._act_deaths(self.view(HAZ_M1, active=True, exhausted=True))
        self.assertIn("M1", dies)
        g = Core._gains_line([dict(self.SHOT)], [], {"id": "M1"}, dies=dies)
        self.assertIn("M1 (active) attack E2", g)
        self.assertIn("CANNOT HAPPEN: M1 is defeated by its own activation start before it acts", g)
        b = Core._best_shots_line({"shots": [dict(self.SHOT)]}, dies=dies)
        self.assertIn("CANNOT HAPPEN", b)

    def test_a_unit_still_to_activate(self):
        dies = Core._act_deaths(self.view("on activation: Hazardous 3 (hp 1 -> DEFEATED: +2 to the enemy)"))
        self.assertIn("M1", dies)

    def test_the_passivity_stop_does_not_count_it(self):
        dies = Core._act_deaths(self.view(HAZ_M1, active=True))
        self.assertEqual(Core._shot_texts({"shots": [dict(self.SHOT)]}, live=True, dies=dies), [])

    def test_a_heal_that_may_save_it_or_a_later_hit_is_not_marked(self):
        for t in (
            "on activation: Hazardous 3, Regeneration +3 (hp 1 -> 1, the heal counted)",
            "on activation: Hazardous 3 (hp 3 -> DEFEATED unless the heal resolves first)",
            "in Hazardous 3: already hit by it this activation (once per activation); 3 damage when its next "
            "activation starts (hp 1: LETHAL then)",
        ):
            self.assertEqual(Core._act_deaths(self.view(t)), {}, t)

    def test_an_active_unit_whose_start_hit_is_not_lethal_is_not_marked(self):
        # review of S404: the two active-unit patterns need the lethal marker
        for t in (
            HAZ_M1.replace("(hp 1: LETHAL)", "(hp 5)"),
            "in Hazardous 3: it starts this activation on it: 3 damage when the activation-start triggers resolve, "
            "after this window (hp 5)",
        ):
            self.assertEqual(Core._act_deaths(self.view(t, active=True, exhausted=True)), {}, t)

    # review of S404: the Lua row's act_defeat (agent_view.lua AB.activation_defeat) read first; the trait regexes
    # are the fallback for a view without the field. One row, spec/s404 T7's Deathsinger at hp 1 on Hazardous 3.
    T7_TRAIT = "on activation: Hazardous 3 (hp 1 -> DEFEATED: +2 to the enemy)"

    def t7_row(self, **u):
        return dict(
            {"id": "M1", "card": "Masarin Deathsinger", "mine": True, "hp": 1, "max_hp": 8, "traits": [self.T7_TRAIT]},
            **u,
        )

    def test_the_act_defeat_field_is_read_first(self):
        row = self.t7_row(act_defeat=self.T7_TRAIT, traits=["Fallen"])
        self.assertEqual(Core._act_deaths({"units": [row]}), {"M1": self.T7_TRAIT})

    def test_without_the_field_the_traits_are_read(self):
        row = self.t7_row()
        self.assertEqual(Core._act_deaths({"units": [row]}), {"M1": self.T7_TRAIT})

    def test_the_field_does_not_mark_an_exhausted_unit_or_an_enemy(self):
        self.assertEqual(Core._act_deaths({"units": [self.t7_row(act_defeat=self.T7_TRAIT, exhausted=True)]}), {})
        self.assertEqual(Core._act_deaths({"units": [self.t7_row(act_defeat=self.T7_TRAIT, mine=False)]}), {})


class TestHoldLineSaysWhatTheClockLeavesOut(unittest.TestCase):
    """008 p1 (rows 33-107, R1-R4): "PLAY: the deck clock runs the enemy out first and you are not behind on mastery:
    holding your position and denying the enemy's claims wins at the R9 Refresh"; Unnerve grazes (Tormented Head on the
    Atrocity: "Aura of Fear 3, Unnerve 2") and the seat's own Molech's Augury then ran its deck from 13 to 0 by R7."""

    def view(self, skills):
        v = copy.deepcopy(VIEW)
        v["me"]["mastery"], v["opp"]["mastery"] = 20, 20
        v["clock"] = {"first_short": "opp", "opp": {"short_round": 9}, "me": {"extra_draws": ["Molech's Augury"]}}
        v["units"].append(
            {"id": "E5", "card": "Preserved Atrocity", "mine": False, "hp": 12, "max_hp": 18, "skills": skills}
        )
        return v

    def test_the_hold_line_names_the_mills_and_draws_not_counted(self):
        out = Core(Fake([]))._play_text(self.view("Aura of Fear 3, Unnerve 2"))
        self.assertIn("wins at the R9 Refresh; by the deck clock, with no extra draws or mills counted", out)
        self.assertIn("E5 Unnerve 2 (each graze your units score against it discards your top 2)", out)
        self.assertIn("your own extra draws: Molech's Augury", out)

    def test_without_a_mill_it_still_says_the_clock_counts_none(self):
        out = Core(Fake([]))._play_text(self.view("Aura of Fear 3"))
        self.assertIn("with no extra draws or mills counted", out)
        self.assertNotIn("mill your deck:", out)


class TestClaimsAfterMovesAlarm(unittest.TestCase):
    """012 p2 (rows 142-161, R3): at M2's choice RACE read "enemy 21/40, needs 19; end-phase claims as things stand
    (+10 each): husk_1 or husk_5 by E5 (one claim); after those claims: 31, needs 9; if units in claim range after
    moves also claim: up to 41 (40 or more: the game can end this End Phase)"; "!!! THE ENEMY'S OPEN CLAIMS TAKE IT TO
    41" came only after M2, the seat's last unit, had acted. E1 and E6 walked in; the enemy won 41-22."""

    def view(self, **me_race):
        return {
            "phase": "action",
            "me": {"mastery": 20},
            "units": [
                {"id": "M2", "mine": True, "hp": 12, "active": True, "exhausted": True},
                {"id": "M5", "mine": True, "hp": 8, "exhausted": True},
                {"id": "E5", "mine": False, "hp": 6},
            ],
            "husks": [
                {"id": "husk_1", "could_theirs": ["E5", "E1"]},
                {"id": "husk_5", "could_theirs": ["E5", "E6"]},
            ],
            "race": {
                "me": dict({"mastery": 20}, **me_race),
                "opp": {"mastery": 21, "after_claims": {"mastery": 31, "need": 9}, "after_moves": {"mastery": 41}},
            },
        }

    def test_the_alarm_comes_while_a_unit_can_still_act(self):
        v = self.view()
        out = Core._claims_after_moves_alarm(v, v["race"], 40)
        self.assertIsNotNone(out)
        self.assertIn("THE ENEMY'S CLAIMS AFTER MOVES CAN TAKE IT TO 41", out)
        self.assertIn("husk_1 (E5, E1), husk_5 (E5, E6)", out)
        self.assertIn("your units still to act this round: M2", out)

    def test_no_alarm_once_the_lua_open_claims_alarm_is_up_or_nothing_can_act(self):
        v = self.view(claim_win={"mastery": 41})
        self.assertIsNone(Core._claims_after_moves_alarm(v, v["race"], 40))
        v = self.view()
        v["units"][0]["active"] = False
        self.assertIsNone(Core._claims_after_moves_alarm(v, v["race"], 40))

    def test_a_tie_with_your_claims_is_no_alarm(self):
        # review of S404: "strictly ahead" wins; the enemy at 41 against your 41 does not win: no alarm. One below: one.
        v = self.view(after_claims={"mastery": 41})
        self.assertIsNone(Core._claims_after_moves_alarm(v, v["race"], 40))
        v = self.view(after_claims={"mastery": 40})
        self.assertIsNotNone(Core._claims_after_moves_alarm(v, v["race"], 40))


class TestEngineIdsInInfo(unittest.TestCase):
    """017 p1 (row 64): "NOT OFFERED (the engine refuses them now): ...; charge E2 (could not draw straight line to the
    point you chose (blocked by deployed_tragedy_of_greed_7))" -- the blocker is M4."""

    TEXT = (
        "NOT OFFERED (the engine refuses them now): skill Spirit Master (needs 2 different targets in reach, 0 now); "
        "charge E2 (could not draw straight line to the point you chose (blocked by deployed_tragedy_of_greed_7))"
    )

    def test_the_unit_code_replaces_the_engine_id(self):
        core = Core(Fake([]))
        core.units_now = {"M4": {"id": "M4", "card": "Tragedy of Greed"}, "E2": {"id": "E2", "card": "Polinore"}}
        out = core._engine_names(self.TEXT)
        self.assertIn("(blocked by M4 (Tragedy of Greed)))", out)
        self.assertNotIn("deployed_", out)
        line = core._info_line({"type": "last_wail", "info": self.TEXT})
        self.assertIn("blocked by M4 (Tragedy of Greed)", line)


class TestRemovalAtAnEnemyActivationStart(unittest.TestCase):
    """013 p1 (rows 158-162, R4): the Speak no Evil window as E5 activated read "AT STAKE: E5 hp 10, worth 3; ... it can
    attack this activation: M3 (hp 12, RELIC carrier) melee charge; M2 (hp 10, Seeker) melee charge; ...; enemy echo
    13, hand 3 (now)"; the pilot declined, and Blue cast Demanifest on M3 (Anga Pummeler): -10 and a new husk."""

    def test_the_window_names_the_removal_it_does_not_count(self):
        d = prompt(
            55,
            "swift_reaction",
            [
                {"code": "1", "label": "cast Speak no Evil (3)", "kind": "swift", "card": "Speak no Evil"},
                {"code": "2", "label": "decline", "kind": "decline"},
            ],
        )
        d.update(
            unit="E5",
            info="window: enemy activation start. Speak no Evil here: Choose an enemy that is being activated.",
            stakes={"unit": "E5", "hp": 10, "worth": 3},
        )
        ad = Fake([d])
        v = copy.deepcopy(VIEW)
        v["opp"].update(echo=13, hand_size=3)
        v["units"] = [
            {
                "id": "M3",
                "card": "Anga Pummeler",
                "mine": True,
                "hp": 12,
                "max_hp": 12,
                "carrier": True,
                "rank": "elite",
            },
            {"id": "E5", "card": "Umberland Shade", "mine": False, "hp": 10, "max_hp": 10},
        ]
        ad.view_data = v
        ad.query_reply["deck"] = {
            "piles": True,
            "standard": True,
            "cards": [{"card": "Demanifest", "left": 1}, {"card": "Umberland Shade", "left": 1}],
            "reuse": [],
        }
        out = Core(ad).wait_for_turn(1)
        self.assertIn("NOT COUNTED above: the enemy's public cards that take a unit off with no roll", out)
        self.assertIn("M3 (RELIC carrier): Demanifest (1 of its list still to come; costs 6)", out)


if __name__ == "__main__":
    unittest.main()
