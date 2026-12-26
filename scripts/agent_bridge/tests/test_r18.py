"""Round 18, the Python side (reviews 15a-15d: games v37-v40): core.py, the handbook, on the Fake adapter.

python -m unittest scripts.agent_bridge.tests.test_r18
"""

from __future__ import annotations

import json
import re
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from core import TWO_SEAT_WAIT, WALK_START, Core, scrub  # noqa: E402
from test_core import VIEW, Fake, menu, prompt  # noqa: E402


def view(**kw):
    v = json.loads(json.dumps(VIEW))
    v.update(kw)
    return v


def core_at(dec, more=(), vd=None, two_seat=False, **replies):
    ad = Fake([dec, *more, menu(99)])
    ad.query_reply.update(replies)
    if vd is not None:
        ad.view_data = vd
    c = Core(ad, two_seat=two_seat)
    c.wait_for_turn(1)
    return c, ad


def cast_lines(text: str) -> list:
    """Every line of `text` that is about a cast of the other seat: a cast step by any verb, a slot answer, a pick."""
    out = []
    for ln in text.splitlines():
        s = ln.strip()
        if not s.startswith("[OPP]"):
            continue
        body = re.sub(r"^\[OPP\] (?:[ME]\d+ \([^)]*\): )?", "", s)
        for part in re.split(r", (?![^()]*\))", body):
            p = re.sub(r"\s*\[revealed\]\s*$", "", part.strip())
            if WALK_START.match(p) or re.search(r"\(for [^()]+\)\s*$", p):
                out.append(p)
    return out


def leaks(texts: list, card: str, played: bool) -> list:
    """The hidden-information rule of ruling 40 over a seat's replies in order: a line naming `card` that a never-played
    cast left (a step, a slot, a pick, a refusal) is a leak; a played cast's steps only after its played line. The
    card-text reveal ("-> reveals X (the top card of its deck)") and the engine's public "X was not played" stay."""
    bad, seen_played = [], False
    for t in texts:
        for ln in t.splitlines():
            low = ln.lower()
            if "{walk=" in ln:
                bad.append(("a walk mark printed", ln))
            if re.search(r"casts " + re.escape(card.lower()) + r"\b", low):
                seen_played = True
                continue
            if card.lower() not in low:
                continue
            if "-> reveals " in low or "was not played" in low:
                continue
            if not played:
                bad.append(("a line of a cast never played", ln))
            elif not seen_played:
                bad.append(("a step before its played line", ln))
    return bad


class SeatFeed:
    """One seat reading the other seat's event batches, as `_seat_lines` filters them."""

    def __init__(self):
        self.c = Core(Fake([]))
        self.c.seat = "player1"

    def read(self, *batches) -> list:
        return ["\n".join(str(x) for x in self.c._seat_lines(b)) for b in batches]


# the shapes the game side prints (trails v38 p1 #175, v40 p2 #196, round 17 V34), unmarked (the fallback)
RUNEFOLD = [
    "[OPP] action_choose_action -> runefold Liastrum Discharge",
    "[OPP] runefold_pick -> plays from its discard Liastrum Discharge  [revealed]",
    "[OPP] action_select_spell_target -> M2 (Knight) (for Liastrum Discharge)",
]
RUNEFOLD_PLAYED = "[spell] Blue (enemy) casts Liastrum Discharge (channel) on M2 (Knight)"
NEXT_CAST = [
    "[OPP] action_choose_action -> cast Twin Flames",
    "[OPP] action_select_spell_target -> M5 (Revenant) (for Twin Flames)",
    "[spell] Blue (enemy) casts Twin Flames (channel) on M5 (Revenant)",
]
CHAOTIC = ["[OPP] chaotic_impulse -> play (revealed: Ravenous Swarm)  [revealed]"]
CHAOTIC_TARGET = ["[OPP] action_select_spell_target -> E4 (In'Gor) (for Ravenous Swarm)"]
CHAOTIC_PLAYED = "[spell] Red (enemy) casts Ravenous Swarm (channel) on M4 (Archer), E4 (In'Gor)"
MENU_CAST = [
    "[OPP] E2 (Sek'Takar): cast Trample Through, action_select_spell_target: E2 (Sek'Takar) (for Trample Through)",
]
SWIFT = ["[OPP] action_select_spell_slot_position -> to (1,2) (for Rush of Salvation)"]
REFUSED = [
    "[OPP] action_select_spell_target -> M3 (Boar) (for Price of Devotion)",
    "Price of Devotion: not a valid target",
    "[decision] action_select_spell_target: the target was refused: that answer was refused; asked again",
]
LATER = ["[OPP] E2 (Sek'Takar): move to (1,2), end"]


class TestR1FallbackHold(unittest.TestCase):
    """review15b R1 (SEVERE), review15d R1, ruling 40: no mark from the game side (an older Lua): every verb that
    starts a cast is held; a cancelled or never-played one leaves no line, ever."""

    def test_a_cancelled_runefold_cast_leaves_nothing(self):
        out = SeatFeed().read(RUNEFOLD, NEXT_CAST)
        self.assertEqual(leaks(out, "Liastrum Discharge", played=False), [])
        self.assertIn("casts Twin Flames", out[1])
        self.assertIn("cast Twin Flames", out[1])

    def test_a_played_runefold_cast_shows_its_steps(self):
        out = SeatFeed().read(RUNEFOLD, [RUNEFOLD_PLAYED])
        self.assertEqual(out[0], "")
        self.assertIn("runefold (from its discard)", out[1])  # (the pick names the card)
        self.assertIn("plays from its discard Liastrum Discharge", out[1])
        self.assertTrue(out[1].endswith(RUNEFOLD_PLAYED))

    def test_a_cancelled_chaotic_impulse_play_keeps_only_the_reveal(self):
        out = SeatFeed().read(CHAOTIC, CHAOTIC_TARGET, LATER)
        self.assertEqual(leaks(out, "Ravenous Swarm", played=False), [])
        self.assertIn("[OPP] chaotic_impulse -> reveals Ravenous Swarm (the top card of its deck)", out[0])
        self.assertNotIn("play", out[0].replace("reveals", ""))
        self.assertIn("move to (1,2), end", out[2])

    def test_a_played_chaotic_impulse_cast(self):
        out = SeatFeed().read(CHAOTIC, CHAOTIC_TARGET + [CHAOTIC_PLAYED])
        self.assertIn("play (revealed: Ravenous Swarm)", out[1])
        self.assertIn("(for Ravenous Swarm)", out[1])

    def test_menu_cast_swift_and_refused_target_cancelled(self):
        for walk, card in (
            (MENU_CAST, "Trample Through"),
            (SWIFT, "Rush of Salvation"),
            (REFUSED, "Price of Devotion"),
        ):
            out = SeatFeed().read(walk, [f"[OPP] action_select_spell_target -> cancel (for {card})"], LATER)
            self.assertEqual(leaks(out, card, played=False), [], card)

    def test_a_walk_ended_by_a_later_step_never_shows(self):
        # the caster's cancel is its own line (the game side keeps it private): the next public step ends the walk
        for walk, card in (
            (RUNEFOLD, "Liastrum Discharge"),
            (MENU_CAST, "Trample Through"),
            (SWIFT, "Rush of Salvation"),
        ):
            f = SeatFeed()
            out = f.read(walk, LATER, ["[spell] Blue (enemy) casts Twin Flames (channel) on M5 (X)"])
            self.assertEqual(leaks(out, card, played=False), [], card)
            self.assertEqual(f.c.cast_hold, {})

    def test_the_runefold_menu_step_names_no_card(self):
        # (the two-seat cast game: "runefold Twin Flames" and then the pick played Liastrum Stride)
        out = SeatFeed().read(
            [
                "[spell] Red (enemy) casts Liastrum Stride (channel) on E2 (P) {walk=2 played}",
                "[OPP] action_choose_action -> runefold Twin Flames {walk=2}",
                "[OPP] runefold_pick -> plays from its discard Liastrum Stride  [revealed] {walk=2}",
                "[OPP] E2 (P): move to (1,2), runefold Twin Flames {walk=3}, end",
            ]
        )
        self.assertNotIn("Twin Flames", out[0])
        self.assertIn("-> runefold (from its discard)", out[0])

    def test_a_runefold_pick_alone_is_a_walk_start(self):
        out = SeatFeed().read(["[OPP] runefold_pick -> plays from its discard Twin Flames  [revealed]"], LATER)
        self.assertEqual(leaks(out, "Twin Flames", played=False), [])

    def test_a_new_walk_drops_the_unplayed_one_for_good(self):
        # the stale Discharge walk must not surface when a later Discharge cast plays
        out = SeatFeed().read(
            RUNEFOLD,
            NEXT_CAST,
            ["[OPP] action_choose_action -> cast Liastrum Discharge", RUNEFOLD_PLAYED],
        )
        self.assertNotIn("runefold", out[2])
        self.assertIn("cast Liastrum Discharge", out[2])

    def test_the_revealed_tag_alone_never_passes_a_walk_line(self):
        f = SeatFeed()
        out = f.read(
            ["[OPP] action_choose_action -> runefold Twin Flames", "[OPP] jinx_discard -> discards X [revealed]"]
        )
        self.assertEqual(out, [""])
        # with no walk held a "[revealed]" line is public as before
        out = SeatFeed().read(["[OPP] jinx_discard -> discards Ward of Valcaris [revealed]"])
        self.assertIn("discards Ward of Valcaris", out[0])

    def test_a_two_seat_wait_shows_nothing_of_a_cancelled_runefold(self):
        d = dict(menu(1), events=RUNEFOLD + NEXT_CAST)
        c = Core(Fake([d]), two_seat=True)
        c.seat = "player1"
        out = c.wait_for_turn(1)
        self.assertEqual(leaks([out], "Liastrum Discharge", played=False), [])


class TestR1WalkMarks(unittest.TestCase):
    """The Lua contract: " {walk=N}" on a walk's step and slot lines, " {walk=N played}" on its played line, which
    comes first. A marked line passes only once its walk was seen played; every mark is stripped."""

    def test_played_first_then_the_steps(self):
        out = SeatFeed().read(
            [
                "[spell] Blue (enemy) casts Liastrum Discharge (channel) on M2 (Knight) {walk=3 played}",
                "[OPP] action_choose_action -> runefold Liastrum Discharge {walk=3}",
                "[OPP] runefold_pick -> plays from its discard Liastrum Discharge  [revealed] {walk=3}",
            ]
        )
        self.assertEqual(leaks(out, "Liastrum Discharge", played=True), [])
        self.assertIn("runefold (from its discard)", out[0])
        self.assertNotIn("{walk", out[0])

    def test_steps_of_a_walk_played_in_an_earlier_reply(self):
        f = SeatFeed()
        out = f.read(
            ["[swift] Blue (enemy) casts Rush of Salvation on E2 (X) {walk=4 played}"],
            ["[OPP] action_select_spell_slot_position -> to (1,2) (for Rush of Salvation) {walk=4}"],
        )
        self.assertIn("to (1,2) (for Rush of Salvation)", out[1])

    def test_a_marked_walk_never_played_is_never_shown(self):
        for walk in (
            ["[OPP] chaotic_impulse -> play (revealed: Ravenous Swarm)  [revealed] {walk=7}"],
            [
                "[OPP] E1 (Boar): move to (1,2), cast Trample Through {walk=8}, action_select_spell_target: E1 (B) {walk=8}"
            ],
            ["[OPP] runefold_pick -> plays from its discard Twin Flames  [revealed] {walk=9}"],
        ):
            f = SeatFeed()
            out = f.read(walk, LATER)
            text = "\n".join(out)
            self.assertNotIn("{walk", text)
            for card in ("Ravenous Swarm", "Trample Through", "Twin Flames"):
                self.assertEqual(leaks(out, card, played=False), [], card)
        # the merged row keeps its public part
        self.assertIn(
            "move to (1,2)",
            SeatFeed().read(walk[:0] + ["[OPP] E1 (Boar): move to (1,2), cast Trample Through {walk=8}"])[0],
        )

    def test_the_card_text_reveal_line_is_public(self):
        ln = "[OPP] chaotic_impulse -> reveals Ravenous Swarm (the top card of its deck)"
        out = SeatFeed().read([ln, "[OPP] chaotic_impulse -> play (revealed: Ravenous Swarm) {walk=2}"])
        self.assertEqual(out, [ln])

    def test_an_engine_line_of_an_unplayed_walk_is_held(self):
        out = SeatFeed().read(["Telekinesis: the destination overlaps Starcast Halls {walk=6}"], LATER)
        self.assertNotIn("Telekinesis", "\n".join(out))

    def test_a_marked_step_held_then_played_comes_out(self):
        out = SeatFeed().read(
            ["[OPP] action_choose_action -> cast Healing Light {walk=5}"],
            ["[spell] Red (enemy) casts Healing Light (channel) on E5 (X) {walk=5 played}"],
        )
        self.assertEqual(out[0], "")
        self.assertIn("cast Healing Light", out[1])
        self.assertTrue(out[1].endswith("on E5 (X)"))


class TestR2DangerStops(unittest.TestCase):
    """review15b R2, review15d T1: the Lua danger stops on moves / charges / skills; once per unit per round."""

    EXPO = (
        "M5 lands where the enemy's summed attacks reach its hp: 6 attacks, mean 17.5 dmg on hp 12, together kill 99%"
    )

    def test_a_move_stops_once_then_says_a_line(self):
        c, ad = core_at(menu(1), check_move={"valid": True, "stops": [{"text": self.EXPO, "kind": "exposure"}]})
        out = c.act(["move 5,5"])
        self.assertIn(self.EXPO, out)
        self.assertEqual(ad.answers, [])
        out2 = c.act(["move 5,5"])
        self.assertEqual(len(ad.answers), 1)
        self.assertIn("stopped once this round already, so sent", out2)

    def test_a_text_stop_is_classified_by_its_words(self):
        c, ad = core_at(menu(1), toward={"x": 3.0, "z": 3.0, "moved": 4.0, "stops": [self.EXPO]})
        self.assertIn(self.EXPO, c.act(["move toward E1"]))
        self.assertEqual(ad.answers, [])
        c.act(["move toward E1"])
        self.assertEqual(len(ad.answers), 1)

    def test_bang_sends_and_records_nothing(self):
        c, ad = core_at(menu(1), check_move={"valid": True, "stops": [{"text": self.EXPO, "kind": "exposure"}]})
        c.act(["move 5,5!"])
        self.assertEqual(len(ad.answers), 1)
        self.assertEqual(c.stops_said, set())

    def test_a_skill_row_that_provokes(self):
        ft = "M5 provokes E6's free hit first (rules 6.6, refreshed or exhausted): hit 70% for 5, LETHAL on hp 2"
        opts = [
            {"code": "1", "label": "skill Teleport", "kind": "skill", "skill": "Teleport", "stops": [ft]},
            {"code": "2", "label": "end activation", "kind": "end"},
        ]
        c, ad = core_at(menu(1, opts=opts))
        out = c.act(["skill Teleport"])
        self.assertIn(ft, out)
        self.assertEqual(ad.answers, [])

    def test_no_stop_without_the_lua_flag(self):
        # P3: a landing with an exposure text but no stop flag is printed, never stopped on
        ex = {"text": "M1: next activations there: E2 x2, together kill 0%"}
        c, ad = core_at(menu(1), check_move={"valid": True, "exposure": ex})
        c.act(["move 5,5"])
        self.assertEqual(len(ad.answers), 1)

    def test_an_end_stop_names_end_bang(self):
        opts = [
            {"code": "1", "label": "move", "kind": "move", "x": 1.0, "z": 2.0},
            {"code": "2", "label": "end activation", "kind": "end", "stops": [self.EXPO]},
        ]
        c, ad = core_at(menu(1, opts=opts))
        out = c.act(["end"])
        self.assertIn("'end!' ends it anyway", out)
        self.assertEqual(ad.answers, [])
        c.act(["end"])  # the same reason again this round: sent
        self.assertEqual(len(ad.answers), 1)


class TestEndStopOnce(unittest.TestCase):
    def test_the_lua_end_stop_once_per_unit_per_round(self):
        m = dict(menu(1), end_stop=["M1 (worth 10) stays in reach of E2 this round; its defeat: the enemy 35 -> 45"])
        c, ad = core_at(m)
        self.assertIn("stays in reach of E2", c.act(["end"]))
        self.assertEqual(ad.answers, [])
        out = c.act(["end"])
        self.assertEqual(len(ad.answers), 1)
        self.assertIn("stopped once this round already, so ended", out)


class TestR4R11Waits(unittest.TestCase):
    def test_the_reply_that_passes_the_turn_says_what_next(self):
        c, ad = core_at(menu(1))
        ad.queue = [{"status": "waiting", "who": "opponent"}]
        c.two_seat = True
        out = c.act(["end"])
        self.assertIn("STATUS: the turn passed (the opponent decides now): NEXT call wait_for_turn", out)
        again = c.act(["activate M2"])
        self.assertTrue(again.startswith("Nothing was sent: your last reply passed the turn"))

    def test_a_reply_that_shows_the_next_decision_says_no_wait(self):
        c, ad = core_at(menu(1), more=[menu(2)], two_seat=True)
        out = c.act(["move 1,2"])
        self.assertIn("plan done; DECISION #2 below is yours now: act on it (no wait needed)", out)
        c1, _ = core_at(menu(1), more=[menu(2)])
        self.assertNotIn("no wait needed", c1.act(["move 1,2"]))

    def test_a_two_seat_wait_blocks_longer(self):
        self.assertGreater(TWO_SEAT_WAIT, 50)
        c = Core(Fake([]), two_seat=True)
        self.assertEqual(c.max_wait, TWO_SEAT_WAIT)
        self.assertEqual(Core(Fake([])).max_wait, 50.0)


class TestRendering(unittest.TestCase):
    AB = [{"code": "1", "label": "absorb", "kind": "absorb"}, {"code": "2", "label": "decline", "kind": "decline"}]

    def test_r3_the_protected_unit_on_the_absorb_prompt(self):
        st = {"unit": "M7", "hp": 4, "worth": 6, "damage": 4, "absorber": "M2", "absorber_hp": 1}
        d = dict(prompt(1, "damage_absorb", self.AB), stakes=dict(st, absorber_hp_after=0, protected_hp_after=1))
        c, _ = core_at(d)
        out = c._render(c.cur, False)
        self.assertIn("absorber M2 hp 1 -> 0; if absorbed: M7 hp 4 -> 1 (survives)", out)
        pt = "absorbed: M7 hp 4 -> 1 (3 goes past M2's 1 hp): M7 survives"
        d2 = dict(prompt(2, "damage_absorb", self.AB), stakes=dict(st, protected_text=pt, attacks_note=pt))
        c2, _ = core_at(d2)
        self.assertEqual(c2._render(c2.cur, False).count(pt), 1)
        d3 = dict(prompt(3, "damage_absorb", self.AB), stakes=dict(st, protected_text=pt))
        c3, _ = core_at(d3)
        self.assertIn(pt, c3._render(c3.cur, False))

    def test_t5_a_refused_cast_says_nothing_was_spent(self):
        def on_answer(dec, code, value, ad):
            return {"events": ["No valid targets for Price of Devotion."], "next": menu(2)}

        ad = Fake([menu(1), menu(2)], on_answer=on_answer)
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["3"])
        self.assertIn("the cast of Price of Devotion was refused: no valid target for it", out)
        self.assertIn("stays in your hand and nothing was spent", out)

    def test_t5_no_result_while_the_cast_goes_on(self):
        st = {"unit": "M3", "hp": 4, "mine": True, "damage": 4}
        sw = [{"code": "1", "label": "cast Price of Devotion (2)", "kind": "swift", "card": "Price of Devotion"}]
        slot = prompt(2, "action_select_spell_target", [{"code": "1", "label": "target M7", "target": "M7"}])
        c, _ = core_at(dict(prompt(1, "swift_reaction", sw + [{"code": "2", "label": "decline"}]), stakes=st), [slot])
        out = c.act(["1"])
        self.assertIn("the cast goes on (its next choice is below)", out)
        self.assertNotIn("(unchanged)", out)

    def test_p1_done_with_a_staged_unit_unplaced(self):
        opts = [
            {"code": "1", "label": "place Gateway Guardian@(4.8,5.5)", "x": 4.8, "z": 5.5},
            {"code": "2", "label": "done"},
        ]
        c, ad = core_at(prompt(1, "deploy_place", opts))
        out = c.act(["done"])
        self.assertIn("'done' now leaves Gateway Guardian unplaced: it goes back to your hand", out)
        self.assertEqual(ad.answers, [])
        c.act(["done!"])
        self.assertEqual(len(ad.answers), 1)

    def test_r10_no_no_closer_on_a_move_to_reach_point(self):
        c, _ = core_at(menu(1), reach_point={"x": 1.0, "z": 2.0, "closer": False, "attack_type": "ranged"})
        self.assertNotIn("NO CLOSER", c.act(["move to reach E1 ranged"]))
        c2, _ = core_at(menu(1), toward={"x": 1.0, "z": 2.0, "moved": 3.0, "closer": False})
        self.assertIn("NO CLOSER", c2.act(["move toward E1!"]))

    def test_r12_the_waypoint_in_the_detour_stop(self):
        st = 'M1\'s way there is 11.4" by path, 6.6" in a straight line (more than 1.5x and 2" longer)'
        tw = {
            "x": 1.0,
            "z": 2.0,
            "moved": 4.0,
            "stops": [st],
            "via": {"x": 2.2, "z": -2.4, "text": "east of the Halls"},
        }
        c, _ = core_at(menu(1), toward=tw)
        self.assertIn("the way runs via (2.2,-2.4) (east of the Halls)", c.act(["move toward E1"]))

    def test_s4_the_trigger_order_label_as_printed(self):
        o = [
            {"code": "1", "label": "resolve next: Relentless Surge"},
            {"code": "2", "label": "resolve next: Regeneration — Muq'Tovor, Bodybreaker [M1]"},
        ]
        c = Core(Fake([]))
        c.orders.set("legacy relentless_surge never")
        got = c._auto_rule(prompt(1, "concurrent_trigger_order", o))
        self.assertEqual(got[0], "2")

    def test_s5_the_charge_refusal_is_labelled(self):
        rq = {
            "reach": [
                {
                    "id": "E5",
                    "why": "out of range",
                    "after_move": {"x": 0.6, "z": 8.6, "move": 1, "attack_type": "ranged"},
                    "charge_why": "no line of sight to target (blocked by E2)",
                }
            ]
        }
        c, _ = core_at(menu(1), reach=rq)
        self.assertIn("ranged attack; no charge: no line of sight to target", c.reach("M1"))

    def test_s8_a_label_without_brackets_and_inch_marks(self):
        opts = [
            {"code": "1", "label": 'discard Consume Carcass (2) for a move of up to 3"'},
            {"code": "2", "label": "x"},
        ]
        c, ad = core_at(prompt(1, "relentless_surge", opts))
        c.act(["discard Consume Carcass for a move of up to 3"])
        self.assertEqual(ad.answers[0][1], "1")

    def test_t10_no_race_facts_at_game_over(self):
        rc = {"me": {"mastery": 41, "trend": "mastery: +3 since R5"}, "opp": {"mastery": 22}}
        c = Core(Fake([]))
        self.assertIn("race_facts", c._view_lines(view(race=rc)))
        self.assertNotIn("race_facts", c._view_lines(view(race=rc, phase="game_over")))

    def test_r9_the_enemys_claims_now_move_the_need(self):
        ck = {
            "first_short": "both",
            "both_short_round": 13,
            "me": {"deck": 21, "short_round": 13},
            "opp": {"deck": 21, "short_round": 13},
        }
        rc = {"me": {"mastery": 10}, "opp": {"mastery": 20, "after_claims": {"mastery": 30}}}
        # AMENDED S319 (triage7 item 1): the deck end's words only within 2 rounds of it; R11 for the R13 Refresh
        v = view(round=11, clock=ck, race=rc, me=dict(VIEW["me"], mastery=10), opp=dict(VIEW["opp"], mastery=20))
        L = Core(Fake([]))._view_lines(v)
        self.assertIn("+11 net needed", L["clock"])
        self.assertIn("(+21 after the end-phase claims: you 10, the enemy 30)", L["clock"])

    def test_s13e_no_deck_alarm_once_the_enemy_is_at_40(self):
        ck = {
            "first_short": "both",
            "both_short_round": 13,
            "me": {"deck": 21, "short_round": 13},
            "opp": {"deck": 21, "short_round": 13},
        }
        v = view(clock=ck, me=dict(VIEW["me"], mastery=30), opp=dict(VIEW["opp"], mastery=43))
        self.assertNotIn("!!! DECK", Core(Fake([]))._view_lines(v)["clock"])

    def test_the_first_strike_line_once_per_prompt(self):
        fs = "AT STAKE (initiative R4): the enemy's units can attack: E5 -> M7 (melee x2 no move, hp 6)"
        d = dict(prompt(5, "initiative_bid_holder", [{"code": "1", "label": "pass"}]), info="BID FACTS: x. " + fs)
        c, _ = core_at(d)
        self.assertIn("as shown for this prompt", c.state("full"))
        self.assertNotIn("E5 -> M7", c.state("full!"))

    def test_p4_deck_enemy_named_in_the_first_view_once(self):
        c = Core(Fake([menu(1), menu(2)]))
        first = c.wait_for_turn(1)
        self.assertIn("`deck enemy` gives the enemy Seeker's standard deck list", first)
        c.act(["move 1,2"])
        self.assertNotIn("`deck enemy`", c.state("full"))


class TestMinorRows(unittest.TestCase):
    def test_t6_the_skill_position_prompt_has_its_grammar(self):
        d = prompt(
            1, "action_select_skill_position", [{"code": "1", "label": "battlefield centre@(0,0)", "x": 0, "z": 0}]
        )
        c, _ = core_at(d)
        # AMENDED efficiency pass: the fixed help once a game (core_at's wait showed it) and in a full state
        self.assertIn("any point 'at X,Z'", c.state("full"))

    def test_t9_own_units_closing_the_way_stop_the_step(self):
        st = 'your own M2, M3 close the way (10.8" with them out of the way): move M2 first'
        tw = {"x": 1.0, "z": 2.0, "moved": 1.5, "left": 12.0, "stopped": st, "goal_now": 14.0, "goal_after": 12.5}
        c, ad = core_at(menu(1), toward=tw)
        out = c.act(["move toward husk_3"])
        self.assertIn("move M2 first", out)
        self.assertEqual(ad.answers, [])
        near = dict(tw, left=2.0, moved=4.0, goal_after=2.0)
        c2, ad2 = core_at(menu(1), toward=near)
        c2.units_now["M1"] = {"spd": 6}
        c2.act(["move toward husk_3"])
        self.assertEqual(len(ad2.answers), 1)

    def test_t11b_one_card_highest_and_last(self):
        t = "BID FACTS: the enemy's 2 revealed bids this game: highest Bloodfeast Raptor (8, R5), last Bloodfeast Raptor (8, R5)"
        self.assertIn("highest and last: Bloodfeast Raptor (8, R5)", scrub(t))
        t2 = "highest Demanifest (6, R1), last Amblis Transposition (4, R4)"
        self.assertEqual(scrub(t2), t2)


class TestRound18bFields(unittest.TestCase):
    SL = "enemy standard list: 3 cancels / preventions (2x Ward of Valcaris, Neutralizing Ward), 1 seen played"

    def test_the_standard_list_is_kept_when_a_helper_view_takes_it(self):
        ad = Fake([menu(1), menu(2)])
        c = Core(ad)
        c.wait_for_turn(1)
        ad.view_data = view(opp=dict(VIEW["opp"], standard_list=self.SL))
        c._view(None)  # a view read for something else (an order, a helper): the line would be lost
        ad.view_data = view()
        out = c.act(["move 1,2"])
        c.cur = menu(2)
        self.assertIn("enemy standard list: 3 cancels / preventions", out)
        self.assertNotIn("enemy standard list", c._render(c.cur, False))  # unchanged: not again

    def test_defeats_need_heads_the_list(self):
        rc = {
            "me": {"mastery": 10},
            "opp": {
                "mastery": 30,
                "defeats_need": 11,
                "defeats": [{"target": "M3", "worth": 10, "by": ["E2"]}],
            },
        }
        L = Core(Fake([]))._view_lines(
            view(race=rc, me=dict(VIEW["me"], mastery=10), opp=dict(VIEW["opp"], mastery=30))
        )
        self.assertIn("worth 11+", L.get("race_defs", "") + L.get("race_now", ""))

    def test_pending_before_reductions(self):
        st = {"unit": "E10", "hp": 12, "worth": 7, "damage": 8, "pending": 9}
        c, _ = core_at(
            dict(
                prompt(1, "knockback_decision", [{"code": "1", "label": "push 1"}, {"code": "2", "label": "x"}]),
                stakes=st,
            )
        )
        self.assertIn("damage 8 (9 before its reductions)", c._render(c.cur, False))

    def test_a_refused_point_names_the_nearest(self):
        q = {"valid": False, "reason": "would overlap M2", "nearest": {"x": -14.0, "z": 10.4}}
        opts = [{"code": "1", "label": "place Knight@(1,1)", "x": 1.0, "z": 1.0}, {"code": "2", "label": "done"}]
        c, ad = core_at(prompt(1, "deploy_place", opts), check_place=q)
        out = c.act(["place -14,10"])
        self.assertIn("'place -14,10.4' is the nearest point that fits", out)
        self.assertEqual(ad.answers, [])

    def test_the_lua_runefold_wording_is_kept(self):
        ln = "[OPP] action_choose_action -> runefold (a spell from its discard)"
        out = SeatFeed().read(
            ["[spell] Blue (enemy) casts Twin Flames (channel) on M5 (X) {walk=1 played}", ln + " {walk=1}"]
        )
        self.assertIn(ln, out[0])


class TestR6Size(unittest.TestCase):
    def test_identical_exposure_halves_once(self):
        h = "E3 ranged x1 (after a move) = 1 attack, mean 2.3 dmg on hp 16, together kill 0%"
        t = f"EXPOSURE M5: rest of this round: {h}; their next activations there: {h}; its defeat: the enemy +4"
        # AMENDED fix round 4 (b3p_s5): the second label reads "next round (their next activations) there"; AMENDED
        # S273 fix round (view_verify A6): "each of", the two figures apart, never a sum (the Lua wording)
        self.assertEqual(
            scrub(t),
            f"EXPOSURE M5: each of this round and next round (their next activations) there: {h}; its defeat: the "
            "enemy +4",
        )
        t2 = f"(move plan: to (1,2); rest of this round: {h}; their next activations there: {h})"
        self.assertTrue(scrub(t2).endswith(f"each of this round and next round (their next activations) there: {h})"))
        diff = f"rest of this round: {h}; their next activations there: E3 ranged x2 = 2 attacks, kill 5%"
        self.assertEqual(
            scrub(diff), diff.replace("their next activations there", "next round (their next activations) there")
        )

    def test_could_pairs_grouped_and_banished_dropped(self):
        t = (
            "exposed there to: E9, E7 COULD with Adrenaline Rush (seen played: discard), E6 COULD with Adrenaline Rush "
            "(seen played: discard); x"
        )
        self.assertEqual(scrub(t), "exposed there to: E9, E7/E6 COULD with Adrenaline Rush (seen played: discard); x")
        b = (
            "exposed there to: E1 COULD with Liastrum Stride (seen: banished, never cast), E2 COULD with Liastrum "
            "Stride (seen: banished, never cast), E6 (the target, if it survives); DRAWS"
        )
        self.assertEqual(scrub(b), "exposed there to: E6 (the target, if it survives); DRAWS")
        only = "exposed there to: E1 COULD with Liastrum Stride (seen: banished, never cast)"
        self.assertEqual(scrub(only), only)  # never an empty list

    def test_a_zero_activation_effect_is_left_out(self):
        t = "1=activate M1 (Revenant) (on activation: Regeneration +3 (hp 17 -> 17)) | 2=activate M2 (X) (on activation: Regeneration +3 (hp 10 -> 13))"
        self.assertEqual(
            scrub(t), "1=activate M1 (Revenant) | 2=activate M2 (X) (on activation: Regeneration +3 (hp 10 -> 13))"
        )


class TestHandbook(unittest.TestCase):
    def test_the_facts_and_the_size(self):
        hb = (HERE / "HANDBOOK.md").read_text(encoding="utf-8")
        for fact in (
            "EXHAUSTED ones too",
            "(Teleport, Heal, Pray)",
            "A graze is not a hit",
            "an exhausted unit acts on a grant",
            "a tie goes to the challenger (the holder loses initiative and its card)",
            "`deck enemy`",
            "no unit activates while another is active",
            "60 s in a two-agent game",  # S174 (LD3-2, amended): the core's waits end below the 75 s bound
            "a melee attack never provokes",
        ):
            self.assertIn(fact, hb)
        self.assertLessEqual(len(hb.encode("utf-8")), 36282)


if __name__ == "__main__":
    unittest.main()
