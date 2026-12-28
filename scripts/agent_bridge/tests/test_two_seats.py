"""Two-agent games (two_seats.py): one console game, both seats piloted, each through its own session.

- TestHiddenInformation: a whole scripted game in process; every reply each seat gets is checked against the other
  seat's secrets at that moment (its hand, read off the console; its face-down bid until both have bid; its
  mulligan choice until both have chosen), the turn hand-over, the reaction windows that wake the seat not active.
- TestSeatTimeout: a seat whose pilot never answers is answered by the built-in bot after the timeout, counted.
- TestServer: `cli.py serve --two-seats` over HTTP: a token reaches its own seat only, and one full game with two
  scripted pilots (each in its own thread) completes end to end.

    python -m unittest discover -s scripts/agent_bridge/tests -v
"""

from __future__ import annotations

import json
import re
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
from core import WALK_START  # noqa: E402
from session import two_seat_sessions  # noqa: E402
from two_seats import SEATS, other  # noqa: E402

# test-only probe of the console (a fixed chunk, no data in it): both seats' cards, the board, who acts
SECRETS_LUA = r"""
local function names(list)
    local t = {}
    for _, c in ipairs(list or {}) do
        local n = type(c) == "table" and (c.name or c.card_name) or c
        if type(n) == "string" then t[#t + 1] = n end
    end
    return t
end
local s = { round = State.round, active = State.active_player, pending = C.pending and C.pending.pk or nil }
for _, pk in ipairs({ "player1", "player2" }) do
    local pl = State.players and State.players[pk] or {}
    s[pk] = { hand = names(pl.hand), deck = names(pl.deck), discard = names(pl.discard), banish = names(pl.banish) }
    -- the seat's printed standard list (public, ruling 24), as the view reads it
    local okl, lst = pcall(function() return AgentView.standard_deck(pk) end)
    s[pk].standard_list = names(okl and type(lst) == "table" and lst or {})
end
local board = {}
for _, u in pairs(State.units or {}) do
    board[#board + 1] = u.card_name
    for _, a in ipairs(u.attachments or {}) do
        board[#board + 1] = type(a) == "table" and (a.name or a.card_name) or a
    end
end
s.board = board
p(GAME_REF.json(s))
"""

BIDS = {"setup_bid", "initiative_bid_challenger", "initiative_bid_holder"}
REACTIONS = {
    "swift_reaction",
    "retaliation_offer",
    "damage_absorb",
    "andravons_protection",
    "divine_retribution",
    "calderas_fist",
}
WAITING = {"status": "waiting", "who": "opponent"}


def secrets(game) -> dict:
    with game.io:
        n = game.ad._send(SECRETS_LUA)
        got = game.ad._wait(n, 60)
    return game.ad._parse(got or "", n)


def named(name: str, text: str) -> bool:
    return re.search(r"(?<![\w'])" + re.escape(name) + r"(?![\w'])", text) is not None


# step 12 (R13): EXPOSURE's "not counted: ... its standard list's, not seen played yet: A (kind), B (kind)" names cards
# of the enemy's printed standard list (public, ruling 24) computed from public facts alone (the list less the copies
# seen in its discard / banish / on the table, less those seen cast: AB.extra_attack_caveat, AB.copies_left; never its
# hand or deck: spec/s344_step12_review_view_spec.lua "R13 hidden"). Those names are no leak; the clause is taken out of
# the text before the name check only when every name in it is on that list (any other name stays and is checked)
UNSEEN_LIST = re.compile(r"its standard list's, not seen played yet: ((?:[^(),;]+? \([^()]*\)(?:, )?)+)")
UNSEEN_ITEM = re.compile(r"([^(),;]+?) \([^()]*\)(?:, |$)")


def scrub_public_list(text: str, std_list) -> str:
    """`text` with each unseen-list clause whose every card is on the enemy's printed `std_list` taken out."""
    listed = set(std_list or ())

    def one(m: re.Match) -> str:
        cards = [c.strip() for c in UNSEEN_ITEM.findall(m.group(1))]
        if cards and all(c in listed for c in cards):
            return "its standard list's, not seen played yet: [public list]"
        return m.group(0)

    return UNSEEN_LIST.sub(one, text)


def step_confirmed(step: dict, x: dict, moved: list) -> bool:
    """A kill_plan step is one `reach` confirms: its way (now / charge / after a move), or any way once an earlier step
    moved a unit. (round 8 H3, as test_console.confirmed reads it: a free move and then a charge, Dash's "During this
    unit's activation, it may perform a free move", is a charge reach names in charge_dash.)"""
    any_way = bool(x.get("now") or x.get("charge") or x.get("charge_dash") or x.get("after_move"))
    same = {
        "now": x.get("now"),
        "charge": x.get("charge") or x.get("charge_dash"),
        "move": x.get("after_move"),
    }[step["via"]]
    return bool(same or (moved and any_way))


def decision_type(text: str) -> str | None:
    m = re.search(r"DECISION #\d+ (\S+)", text)
    return m.group(1) if m else None


def cast_choice(d: dict, st: dict) -> str | None:
    """Round 18 (ruling 40; review15b R1, review15d R1): the casting pilot starts casts by every verb it is offered
    (a menu cast, `runefold X`, Chaotic Impulse's play, a swift) and cancels every other one at its first slot prompt,
    so both a resolved and a cancelled walk of each kind reach the other seat's replies."""
    opts = d.get("options") or []
    ty = str(d.get("type") or "")
    lab = lambda o: str(o.get("label") or "").lower()  # noqa: E731
    if ty == "action_choose_action" and d.get("unit_mine", True) and st.get("walks", 0) < 24:
        o = next((o for o in opts if lab(o).startswith("runefold ")), None) or next(
            (o for o in opts if o.get("kind") == "spell"), None
        )
        if o:
            st["walks"] = st.get("walks", 0) + 1
            st["open"] = "runefold" if lab(o).startswith("runefold ") else "cast"
            return o["code"]
    if ty == "chaotic_impulse":
        o = next((o for o in opts if lab(o).startswith("play")), None)
        if o:
            st["open"] = "chaotic"
            return o["code"]
    if ty == "swift_reaction" and st.get("swifts", 0) < 6:
        o = next((o for o in opts if o.get("kind") == "swift"), None)
        if o:
            st["swifts"] = st.get("swifts", 0) + 1
            st["open"] = "swift"
            return o["code"]
    if (ty.startswith("action_select_spell_") or ty == "runefold_pick") and st.get("open"):
        c = next((o for o in opts if o.get("kind") == "cancel" or lab(o) == "cancel"), None)
        if c and ty != "runefold_pick" and not st.get("resolve_next"):
            done = st.setdefault("done", {})
            done[st["open"] + " cancelled"] = done.get(st["open"] + " cancelled", 0) + 1
            st["open"], st["resolve_next"] = None, True
            return c["code"]
        if ty != "runefold_pick":
            done = st.setdefault("done", {})
            done[st["open"] + " answered"] = done.get(st["open"] + " answered", 0) + 1
            st["resolve_next"] = False
    return None


def choose(d: dict, seat: str, st: dict, caster: bool = False) -> str:
    """The scripted pilot: option 1; at a bid, the first card; player1 redraws its first opening hand. `caster`:
    cast_choice first."""
    opts = d.get("options") or []
    ty = d.get("type")
    if caster:
        c = cast_choice(d, st)
        if c is not None:
            return c
    if ty in BIDS:
        card = next((o for o in opts if o.get("card")), None)
        if card:
            return card["code"]
    if ty == "mulligan" and seat == "player1" and not st.get("redrew"):
        st["redrew"] = True
        o = next((o for o in opts if "mulligan" in str(o.get("label")).lower()), None)
        if o:
            return o["code"]
    return (opts[0]["code"] if opts else "1") if opts else "1"


class TestHiddenInformation(unittest.TestCase):
    """One whole game, both seats scripted, every reply measured."""

    SEEKERS = ("sigrith", "thundersteps")
    SEED = 3
    CASTER = False

    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.mkdtemp(prefix="agent_bridge_two_")
        cls.game, cls.ss = two_seat_sessions(*cls.SEEKERS, seed=cls.SEED, workdir=cls.tmp)
        for s in cls.ss.values():
            # AMENDED efficiency pass: this driver plays both seats from one thread, so an act must not wait on for
            # its seat's next decision (the other seat's turn would never come); TestServer's threaded pilots keep it
            s.core.act_fold_s = 0
            # S302 (M18): nor may an answer whose next decision is not known yet pull for it: the two-seat default
            # (core act_wait_s 5 s) waits for a decision only the other seat's turn brings, so every hand-over act
            # of this one-thread driver cost 5 s and the whole game ran past an hour (measured: acts of 5.0-5.1 s)
            s.core.act_wait_s = 0
        try:
            cls.rec = cls.play()
        except BaseException:
            cls.tearDownClass()
            raise

    @classmethod
    def tearDownClass(cls):
        for s in cls.ss.values():
            if s.core is not None:
                s.call("stop")

    @classmethod
    def play(cls, max_calls: int = 4000) -> dict:
        game, ss = cls.game, cls.ss
        rec = {
            "leaks": [],
            "replies": {s: 0 for s in SEATS},
            "checked_names": 0,
            "bid_checks": 0,
            "mulligan_checks": 0,
            "reactions": [],
            "waiting_json": 0,
            "handover": None,
            "over": {},
            "calls": 0,
            "pilot": {},
            "husk_by": {s: {} for s in SEATS},
            "kill_checks": {},
            "kill_steps": 0,
            "kill_bad": [],
        }
        held: dict = {}  # seat -> {"kind", "card"|"choice", "hand"}: its answer the other seat must not see yet
        snap = secrets(game)

        def check(seat: str, text: str, before: dict, after: dict):
            rec["replies"][seat] += 1
            opp = other(seat)
            # amended S186 (the game now reaches a Demanifest on the enemy's last Bloodfeast Raptor): a unit that
            # stood on the board before the call and went back to its owner's hand in it was seen by both seats
            public = set(after["board"]) | set(before["board"])
            for pk in SEATS:
                public |= set(after[pk]["discard"]) | set(after[pk]["banish"])
            public |= set(after[seat]["hand"]) | set(after[seat]["deck"])
            public |= set(before[seat]["hand"]) | set(before[seat]["deck"])
            # amended round 18 (the casting game: Molech's Augury's reveal named a card the opponent then held): a card
            # a public reveal line named to this seat is public for it (ruling 39: the Augury reveal; Chaotic Impulse,
            # Echo of Sarstan reveal by their text)
            known = rec.setdefault("revealed", {}).setdefault(seat, set())
            for nm in re.findall(r"reveals (.+?)(?= \(| from |: |$)", text, re.M):
                known.add(nm.strip())
            for nm in re.findall(r"ENEMY KNOWN CARD: (.+?) \(\d+\)", text):
                known.add(nm.strip())
            public |= known
            secret = (set(before[opp]["hand"]) | set(after[opp]["hand"])) - public
            h = held.get(opp)
            if h and h["kind"] == "bid" and h["card"] not in public:
                secret.add(h["card"])
                rec["bid_checks"] += 1
            scan = scrub_public_list(text, after[opp].get("standard_list"))
            for name in secret:
                rec["checked_names"] += 1
                if named(name, scan):
                    rec["leaks"].append((seat, name, text[:2000]))
            if h and h["kind"] == "mulligan":
                rec["mulligan_checks"] += 1
                for ln in text.splitlines():
                    if "[OPP] mulligan ->" in ln and "shown once you have answered" not in ln:
                        rec["leaks"].append((seat, "mulligan choice", ln))
                m = re.search(r"enemy mastery \S+ echo \S+ hand (\d+) deck (\d+)", text)
                if m and int(m.group(1)) != h["hand"]:
                    rec["leaks"].append((seat, "mulligan hand size", m.group(0)))
            # a claimed husk's owner label as this seat reads it ("husk_2 (you)"): the latest one per husk
            for used in re.findall(r"claimed, used up: ([^\n|]*)", text):
                for hid, by in re.findall(r"(husk_\d+) \((you|enemy)\)", used):
                    rec["husk_by"][seat][hid] = by
            # amended round 17 (review14b K13(4)): a two-seat wait is the plain STATUS line, never JSON; the reply
            # still names nothing (a counter of short waits, and any JSON reply is a leak check failure)
            if text.strip().startswith("STATUS: waiting"):
                rec["waiting_json"] += 1
                if text.strip() not in (
                    "STATUS: waiting (again)",
                    "STATUS: waiting (the opponent is deciding); call wait_for_turn again (CLI: wait)",
                    "STATUS: waiting (the opponent is playing); call wait_for_turn again (CLI: wait)",
                ):
                    rec["leaks"].append((seat, "waiting reply", text))
            elif text.strip().startswith("{") and '"status"' in text:
                rec["leaks"].append((seat, "waiting reply as JSON", text))
            # round 17 (review14d M1, review14b K7, rulings 33 / 40): nothing of the other seat's cast before it
            # resolves: a slot answer "(for X)" only once that cast's played line was shown (this reply or an earlier
            # one of this seat: the game side may send the steps after it), never a cancel of one
            played = rec.setdefault("played", {}).setdefault(seat, set())
            played |= set(re.findall(r"(?:casts|plays) (.+?)(?: \(\w+\))?(?: on .*| in response.*)?$", text, re.M))
            played |= set(re.findall(r"^\s*(.+?) is cancelled", text, re.M))
            # round 18 (ruling 40; review15b R1, review15d R1): no walk mark is ever printed, and a cast step by ANY
            # verb (cast, runefold, the Runefold pick, Chaotic Impulse's play) only once its cast was played
            if "{walk=" in text:
                rec["leaks"].append((seat, "a walk mark printed", text[:300]))
            for ln in text.splitlines():
                ln = ln.strip()
                if not ln.startswith("[OPP]"):
                    continue
                body = re.sub(r"^\[OPP\] (?:[ME]\d+ \([^)]*\): )?", "", ln)
                for part in re.split(r", (?![^()]*\))", body):
                    mw = WALK_START.match(re.sub(r"\s*\[revealed\]\s*$", "", part.strip()))
                    card = next((g for g in mw.groups() if g), None) if mw else None
                    if card and card.startswith("("):
                        card = None  # the Runefold menu step names no card (core._runefold_step); its pick does
                    if card and card not in played and not re.search(r"casts " + re.escape(card) + r"\b", text):
                        rec["leaks"].append((seat, "an unresolved cast's step", ln))
                if re.search(r"-> cancel \(for [^()]+\)", ln):
                    rec["leaks"].append((seat, "a cancelled cast", ln))
                for card in re.findall(r"\(for ([^()]+)\)", ln):
                    if card not in played and not re.search(
                        r"(?:casts|plays) " + re.escape(card) + r"\b|" + re.escape(card) + " is cancelled", text
                    ):
                        rec["leaks"].append((seat, "an unresolved cast's slot", ln))

        def call(seat, fn, args):
            nonlocal snap
            before = snap
            out = ss[seat].call(fn, args)
            rec["calls"] += 1
            snap = secrets(game)
            check(seat, out, before, snap)
            return out

        def kill_check(seat: str, d: dict):
            """review5 item 2 on two-seat positions: every kill_plan step of this seat is one reach confirms (a step
            an earlier one makes possible names it: ONLY AFTER); the helper replies leak nothing of the other seat."""
            ad = ss[seat].core.adapter
            v = ad.view(d.get("unit"))
            reach_of: dict = {}
            for u in v.get("units") or []:
                if u.get("mine"):
                    continue
                kp = ad.query("kill_plan", target=u["id"])
                check(seat, "KILL_PLAN " + json.dumps(kp), snap, snap)
                rec["replies"][seat] -= 1  # (a helper reply, not one of the seat's game replies)
                moved: list = []
                for step in kp.get("plan") or []:
                    rec["kill_steps"] += 1
                    if step["unit"] not in reach_of:
                        reach_of[step["unit"]] = ad.query("reach", unit=step["unit"])
                    x = next((r for r in reach_of[step["unit"]].get("reach") or [] if r.get("id") == u["id"]), {})
                    if step.get("after"):
                        if not set(step["after"]) <= set(moved):
                            rec["kill_bad"].append((seat, step, u["id"]))
                    elif not step_confirmed(step, x, moved):
                        rec["kill_bad"].append((seat, step, u["id"], x))
                    if step["via"] != "now" and step.get("x") is not None:
                        moved.append(step["unit"])

        def turn(seat: str) -> str | None:
            s = ss[seat]
            r = call(seat, "wait_for_turn", {"timeout_s": 0.2})
            if "GAME OVER" in r:
                rec["over"][seat] = r[r.index("GAME OVER") :].splitlines()[0]
                return None
            if r.strip().startswith("STATUS: waiting"):  # amended round 17 (K13(4)): the plain wait line
                return None
            d = s.core.cur or {}
            ty = d.get("type")
            if (
                ty == "action_choose_action"
                and d.get("unit_mine")
                and (d.get("round") or 0) >= 2
                and rec["kill_checks"].get(seat, 0) < 3
            ):
                rec["kill_checks"][seat] = rec["kill_checks"].get(seat, 0) + 1
                kill_check(seat, d)
            if ty in REACTIONS:
                rec["reactions"].append((seat, ty, snap.get("active")))
            code = choose(d, seat, rec["pilot"].setdefault(seat, {}), cls.CASTER)
            o = next((o for o in d.get("options") or [] if o.get("code") == code), {})
            hand0 = len(snap[seat]["hand"])
            # this seat answers now: the other seat's held answer may be shown in this act's own reply
            answered_first = held.pop(other(seat), None)
            out = call(seat, "act", {"plan": [code]})
            if out.startswith("STOPPED at step 1") and "with '!'" in out.splitlines()[0]:
                out = call(seat, "act", {"plan": [code + "!"]})  # round 9: a flagged move, taken anyway
            tries = 1
            while "REFUSED" in out and tries < 6:
                codes = re.findall(r"(\d+)=", out.split("OPTIONS:")[-1])
                nxt = str(int(code) + 1) if code.isdigit() else "1"
                if nxt not in codes:
                    break
                code, tries = nxt, tries + 1
                o = next((x for x in (s.core.cur or {}).get("options") or [] if x.get("code") == code), {})
                out = call(seat, "act", {"plan": [code]})
            if answered_first is not None:
                pass  # the other seat answered first: both have answered, nothing of this one is held
            elif ty in BIDS and o.get("card") and "REFUSED" not in out:
                held[seat] = {"kind": "bid", "card": o["card"]}
            elif ty == "mulligan" and (held.get(seat) or {}).get("kind") != "mulligan":
                # the sizes as dealt, before the seat's first mulligan answer
                held[seat] = {"kind": "mulligan", "hand": hand0}
            if "GAME OVER" in out:
                rec["over"][seat] = out[out.index("GAME OVER") :].splitlines()[0]
            return out

        k = 0
        while len(rec["over"]) < 2 and rec["calls"] < max_calls:
            k += 1
            # the seat the game waits on (both while it is not known yet); now and then the other one too, so its
            # short wait answers {"status": "waiting", "who": "opponent"}
            pend = game.pending
            order = [pend] if pend in SEATS else list(SEATS)
            if pend in SEATS and k % 20 == 0:
                order.insert(0, other(pend))
            for seat in order:
                if seat in rec["over"]:
                    continue
                out = turn(seat)
                if (
                    rec["handover"] is None
                    and out is not None
                    and "STATUS: waiting" in out
                    and snap.get("pending") == other(seat)
                    and (snap.get("round") or 0) >= 1
                    and "action_choose_action" in str(ss[seat].core.by_type)
                ):
                    rec["handover"] = cls.handover(seat, turn)
        rec["summary"] = {s: ss[s].summary() for s in SEATS}
        rec["dir"] = str(game.dir)
        return rec

    @classmethod
    def handover(cls, seat: str, turn) -> dict:
        """`seat` waits in a thread while the other seat plays; its wait returns once the other has handed over."""
        got: dict = {}

        def wait():
            t = time.monotonic()
            got["reply"] = cls.ss[seat].call("wait_for_turn", {"timeout_s": 40})
            got["s"] = time.monotonic() - t

        th = threading.Thread(target=wait)
        th.start()
        time.sleep(0.6)
        got["blocked"] = th.is_alive()
        n = 0
        while th.is_alive() and n < 40:
            turn(other(seat))
            n += 1
            th.join(0.5)
        th.join(45)
        got["opp_turns"] = n
        return got

    def test_1_no_reply_names_the_other_seats_secret(self):
        r = self.rec
        self.assertEqual(r["leaks"], [], r["leaks"][:3])
        print(
            "\nhidden information:",
            json.dumps(
                {
                    k: r[k]
                    for k in ("replies", "checked_names", "bid_checks", "mulligan_checks", "waiting_json", "calls")
                }
                | {"reactions_off_turn": sum(1 for s, _, a in r["reactions"] if a and a != s)}
            ),
        )
        # (a name the other seat holds, not public and not in the seat's own hand or deck, checked in one reply)
        self.assertGreater(r["checked_names"], 200, "precondition: the other seat held secret cards all game")
        self.assertGreater(r["bid_checks"], 0, "precondition: a seat's reply came while the other's bid was held")
        self.assertGreater(r["mulligan_checks"], 0, "precondition: a reply came while the other's mulligan was held")

    def test_2_the_game_completes_for_both_seats(self):
        r = self.rec
        self.assertEqual(set(r["over"]), set(SEATS), r["over"])
        for seat in SEATS:
            sm = r["summary"][seat]
            self.assertEqual(sm["seat"], seat)
            self.assertGreater(sm["wakeups"], 20)
            self.assertEqual(sm["timeouts"], 0)
            self.assertTrue((Path(r["dir"]) / f"agent_trail_{seat}.jsonl").exists())
        self.assertFalse((Path(r["dir"]) / "agent_trail.jsonl").exists())

    def test_3_a_wait_blocks_while_the_opponent_decides_and_returns_at_its_hand_over(self):
        h = self.rec["handover"]
        self.assertIsNotNone(h, "precondition: a hand-over was probed")
        self.assertTrue(h["blocked"], "the wait blocked while the opponent decided")
        self.assertGreaterEqual(h["opp_turns"], 1)
        self.assertIn("DECISION #", h.get("reply", ""), h.get("reply", "")[:500])
        self.assertGreater(self.rec["waiting_json"], 0, "a short wait returned {'status': 'waiting', ...}")

    def test_4_reaction_windows_wake_the_seat_that_is_not_active(self):
        off_turn = [(s, ty) for s, ty, act in self.rec["reactions"] if act and act != s]
        self.assertTrue(off_turn, self.rec["reactions"][:10])

    def test_6_a_claimed_husk_is_yours_for_one_seat_and_the_enemys_for_the_other(self):
        by = self.rec["husk_by"]
        both = sorted(set(by[SEATS[0]]) & set(by[SEATS[1]]))
        self.assertTrue(both, f"precondition: both seats saw a claimed husk ({by})")
        for hid in both:
            self.assertEqual({by[SEATS[0]][hid], by[SEATS[1]][hid]}, {"you", "enemy"}, (hid, by))

    def test_7_every_kill_plan_step_is_one_reach_confirms_for_both_seats(self):
        r = self.rec
        self.assertEqual(r["kill_bad"], [], r["kill_bad"][:3])
        self.assertEqual(set(r["kill_checks"]), set(SEATS), "precondition: both seats were checked")
        self.assertGreater(r["kill_steps"], 0, "precondition: a kill_plan step to check")

    def test_8_cast_walks_were_exercised(self):
        if not self.CASTER:
            self.skipTest("the casting pilot plays in TestHiddenCasts")
        done = {}
        for st in self.rec["pilot"].values():
            for k, n in (st.get("done") or {}).items():
                done[k] = done.get(k, 0) + n
        print("\ncast walks:", json.dumps(done))
        self.assertGreater(done.get("cast cancelled", 0), 0, done)
        self.assertGreater(done.get("cast answered", 0), 0, done)

    def test_5_each_seats_record_is_its_own(self):
        d = Path(self.rec["dir"])
        for seat in SEATS:
            rows = [json.loads(x) for x in (d / f"agent_trail_{seat}.jsonl").read_text(encoding="utf-8").splitlines()]
            self.assertTrue(rows)
            self.assertEqual({r.get("seat") for r in rows}, {seat})
        rows = [json.loads(x) for x in (d / "decisions" / "game_0.jsonl").read_text(encoding="utf-8").splitlines()]
        pilots = {(r.get("pk") or r.get("seat") or r.get("me")): r.get("pilot") for r in rows if r.get("pilot")}
        self.assertTrue(rows)
        self.assertTrue(any(r.get("pilot") for r in rows), "the format-3 record names the pilot per row")
        self.assertTrue(pilots)


class TestHiddenCasts(TestHiddenInformation):
    """Round 18 (ruling 40): the same game checks with a pilot that starts every cast it can and cancels every other
    one, Runefold Acquisition (Polinore) against Chaotic Impulse (In'Gor)."""

    SEEKERS = ("polinore", "ingor")
    SEED = 4
    CASTER = True


class TestCheckHelpers(unittest.TestCase):
    """The two checks' readers on texts and records shaped like the step 12 game's (no game)."""

    EXPOSURE = (
        "M1: each of this round and next round (their next activations): E1 melee x1 (after a move) = 1 attack, mean "
        "9.0 dmg on hp 18, together kill 1% (kill %: if every listed enemy spends these attacks on it; not counted: its "
        "standard list's, not seen played yet: Adrenaline Rush (an extra action, an attack included), Thunderous "
        "Devastation (an ally's next attack: a graze becomes a hit, a hit a critical hit), Unstoppable Rush (an extra "
        "action, an attack or a charge included)); its defeat: the enemy +10"
    )
    LIST = ["Adrenaline Rush", "Thunderous Devastation", "Unstoppable Rush", "Healing Light"]

    def test_the_public_list_clause_names_no_secret(self):
        scan = scrub_public_list(self.EXPOSURE, self.LIST)
        for name in ("Adrenaline Rush", "Unstoppable Rush", "Thunderous Devastation"):
            self.assertFalse(named(name, scan), scan)
        self.assertIn("; its defeat: the enemy +10", scan)

    def test_a_name_off_the_list_is_still_checked(self):
        scan = scrub_public_list(self.EXPOSURE, ["Adrenaline Rush", "Thunderous Devastation"])
        self.assertTrue(named("Unstoppable Rush", scan), scan)
        self.assertTrue(named("Adrenaline Rush", scan), scan)

    def test_no_list_scrubs_nothing(self):
        self.assertEqual(scrub_public_list(self.EXPOSURE, None), self.EXPOSURE)

    def test_the_same_name_elsewhere_is_still_checked(self):
        text = self.EXPOSURE + "\n[OPP] E2 holds Unstoppable Rush"
        self.assertTrue(named("Unstoppable Rush", scrub_public_list(text, self.LIST)))

    # the step 12 game's record: M4 on E3, the free move then a charge (reach: charge_dash), the step's charge end
    STEP = {"unit": "M4", "via": "charge", "kind": "melee", "x": -9.2, "z": -6.1, "kill": 0, "p_kill": 0}
    REACH = {
        "id": "E3",
        "charge_why": "target out of charge range",
        "charge_dash": {"dash": {"x": -5.2, "z": 4.1}, "x": -9.2, "z": -6.1},
        "after_move_why": "no move + attack",
    }

    def test_a_dash_then_charge_step_is_confirmed_by_charge_dash(self):
        self.assertTrue(step_confirmed(self.STEP, self.REACH, []))

    def test_no_charge_way_at_all_is_not_confirmed(self):
        x = {k: v for k, v in self.REACH.items() if k != "charge_dash"}
        self.assertFalse(step_confirmed(self.STEP, x, []))
        self.assertTrue(step_confirmed(self.STEP, {"charge": True}, []))
        self.assertFalse(step_confirmed(dict(self.STEP, via="move"), self.REACH, []))
        self.assertTrue(step_confirmed(dict(self.STEP, via="move"), self.REACH, ["M1"]))


class TestSeatTimeout(unittest.TestCase):
    """player2's pilot never calls: after the timeout the built-in bot answers its decisions, and the summary says so."""

    def test_a_stalled_seat_falls_back_to_the_hard_bot(self):
        tmp = tempfile.mkdtemp(prefix="agent_bridge_two_timeout_")
        game, ss = two_seat_sessions(seed=5, workdir=tmp, seat_timeout=4.0)
        try:
            p1 = ss["player1"]
            t0 = time.monotonic()
            while game.stats["player2"]["timeouts"] < 3 and time.monotonic() - t0 < 240:
                r = p1.call("wait_for_turn", {"timeout_s": 2})
                if "DECISION #" in r:
                    p1.call("act", {"plan": [(p1.core.cur.get("options") or [{"code": "1"}])[0]["code"] + "!"]})
            sm2 = ss["player2"].summary()
            self.assertGreaterEqual(sm2["timeouts"], 3, sm2)
            self.assertGreaterEqual(sum(sm2["timeouts_by_type"].values()), 3)
            self.assertGreaterEqual(sm2["deciding_s"], 3 * 4.0 - 0.5)
            self.assertEqual(sm2["calls"], 0)
            # the stalled seat's next reply says what the bot did for it
            r2 = ss["player2"].call("wait_for_turn", {"timeout_s": 10})
            self.assertIn("TIMEOUT: no answer within 4 s", r2)
            trail = (Path(tmp) / "agent_trail_player2.jsonl").read_text(encoding="utf-8")
            self.assertIn('"kind": "timeout"', trail)
        finally:
            for s in ss.values():
                if s.core is not None:
                    s.call("stop")


def free_port() -> int:
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    p = s.getsockname()[1]
    s.close()
    return p


class TestServer(unittest.TestCase):
    """`serve --two-seats`: one port, one token per seat."""

    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.mkdtemp(prefix="agent_bridge_two_srv_")
        cls.base = Path(cls.tmp) / "token"
        cls.port = free_port()
        cls.srv = subprocess.Popen(
            [
                sys.executable,
                str(HERE / "cli.py"),
                "--port",
                str(cls.port),
                "--token-file",
                str(cls.base),
                "serve",
                "--two-seats",
                "--seed",
                "11",
                "--workdir",
                str(Path(cls.tmp) / "game"),
                "--pilot1",
                "scripted-1",
                "--pilot2",
                "scripted-2",
            ],
            stdout=subprocess.PIPE,
            text=True,
        )
        cls.srv.stdout.readline()
        cls.srv.stdout.readline()
        cls.tokens = {s: Path(f"{cls.base}_{s}").read_text(encoding="utf-8").strip() for s in SEATS}
        cls.files = {s: Path(f"{cls.base}_{s}") for s in SEATS}

    @classmethod
    def tearDownClass(cls):
        for s in SEATS:
            cls.post(s, {"fn": "stop"})
        try:
            cls.srv.wait(timeout=30)
        except subprocess.TimeoutExpired:
            cls.srv.kill()

    @classmethod
    def post(cls, seat, body, token=None):
        req = urllib.request.Request(
            f"http://127.0.0.1:{cls.port}/",
            data=json.dumps(body).encode(),
            headers={"Content-Type": "application/json", "Authorization": f"Bearer {token or cls.tokens[seat]}"},
            method="POST",
        )
        try:
            with urllib.request.urlopen(req, timeout=120) as r:
                return r.status, r.read().decode()
        except urllib.error.HTTPError as e:
            with e:
                return e.code, e.read().decode()
        except OSError as e:
            return 0, str(e)

    def test_1_a_token_reaches_its_own_seat_only(self):
        self.assertNotEqual(self.tokens["player1"], self.tokens["player2"])
        for seat in SEATS:
            code, text = self.post(seat, {"fn": "state", "args": {"detail": "brief"}})
            self.assertEqual(code, 200, text)
            self.assertIn(f"you ({seat})", text)
            self.assertNotIn(f"you ({other(seat)})", text)
        # a body never names a seat: seat A's token asking for seat B is refused, whatever the function
        for body in (
            {"fn": "state", "seat": "player2"},
            {"fn": "state", "args": {"seat": "player2"}},
            {"fn": "orders", "args": {"text": "retaliate never", "seat": "player2"}},
            {"fn": "act", "args": {"plan": ["1"], "seat": "player2"}},
            {"fn": "wait_for_turn", "args": {"seat": "player2"}},
            {"fn": "summary", "seat": "player2"},
            {"fn": "start_game", "args": {"seed": 1}},
        ):
            code, text = self.post("player1", body)
            self.assertEqual(code, 400, (body, text))
            self.assertIn("refused", text)
        code, text = self.post("player1", {"fn": "state"}, token="not-a-token")
        self.assertEqual(code, 401)
        # orders are the seat's own
        code, text = self.post("player1", {"fn": "orders", "args": {"text": "retaliate never"}})
        self.assertEqual(code, 200, text)
        code, text = self.post("player2", {"fn": "orders", "args": {"text": ""}})
        self.assertNotIn("retaliate never", text)
        code, text = self.post("player1", {"fn": "orders", "args": {"text": "clear"}})
        self.assertEqual(code, 200, text)
        # the summary is the seat's own
        code, text = self.post("player2", {"fn": "summary"})
        self.assertEqual(json.loads(text)["seat"], "player2")

    def test_2_two_scripted_pilots_play_a_full_game(self):
        res: dict = {}

        def pilot(seat):
            calls, waits = 0, 0
            reply = ""
            while calls < 3000:
                code, reply = self.post(seat, {"fn": "wait_for_turn", "args": {"timeout_s": 20}})
                calls += 1
                if "GAME OVER" in reply:
                    break
                if reply.strip().startswith("STATUS: waiting"):  # amended round 17 (K13(4))
                    waits += 1
                    continue
                code_ = "1"
                _, out = self.post(seat, {"fn": "act", "args": {"plan": [code_ + "!"]}})
                calls += 1
                while "REFUSED" in out and calls < 3000:
                    codes = re.findall(r"(\d+)=", out.split("OPTIONS:")[-1])
                    code_ = str(int(code_) + 1)
                    if code_ not in codes:
                        break
                    _, out = self.post(seat, {"fn": "act", "args": {"plan": [code_]}})
                    calls += 1
                if "GAME OVER" in out:
                    reply = out
                    break
            res[seat] = {"calls": calls, "waits": waits, "over": "GAME OVER" in reply, "last": reply[-400:]}

        threads = [threading.Thread(target=pilot, args=(s,)) for s in SEATS]
        t0 = time.monotonic()
        for t in threads:
            t.start()
        for t in threads:
            t.join(3000)
        wall = time.monotonic() - t0
        for seat in SEATS:
            self.assertTrue(res.get(seat, {}).get("over"), res.get(seat))
        sums = {s: json.loads(self.post(s, {"fn": "summary"})[1]) for s in SEATS}
        for seat in SEATS:
            self.assertEqual(sums[seat]["seat"], seat)
            self.assertEqual(sums[seat]["timeouts"], 0)
            self.assertGreater(sums[seat]["waiting_s"], 0)
            self.assertGreater(sums[seat]["deciding_s"], 0)
        print(
            "\ntwo-seat CLI game:",
            json.dumps(
                {
                    "wall_s": round(wall, 1),
                    **{
                        s: {
                            k: sums[s].get(k)
                            for k in ("calls", "wakeups", "auto_answers", "acts", "waiting_s", "deciding_s", "timeouts")
                        }
                        | {"over": (sums[s].get("over") or {}).get("outcome")}
                        for s in SEATS
                    },
                }
            ),
        )


if __name__ == "__main__":
    unittest.main()
