"""Probe A: recorded engine payloads through today's renderer.

The fixtures (tests/fixtures/recorded_prompts.json.xz, built by ../record_fixtures.py from the two-seat console games
v41-v44) are real decision payloads, each with the view the bridge read for it and the seat's step before it. Each one
is rendered twice through a Core on a tape adapter (record_fixtures.TapeAdapter): `full` (a fresh seat's first reply)
and `update` (the step before rendered first). The whole-seat sequences are rendered decision after decision.

Invariants (they hold for any wording, so a deliberate rewording passes them; the golden texts catch the rest):
  I1  no exception, full or update, and in the sequences.
  I2  a decision the bridge shows has its header `DECISION #<N> <type>` (with `unit <U>` when the payload names one),
      N the bridge's own count of the decisions it showed the seat (S180: 1 for a fresh seat's first reply, 1, 2, 3 ...
      along a seat's sequence, never the game side's id);
      a decision the bridge answers itself (a routine, forced or standing-order prompt) is answered with a code the
      payload offered, and is not shown.
  I3  OPTIONS lists every offered code once (`<code>=...`) and no code the payload did not offer. Fold rule
      (core.DEAD_LABELS): the bot's fallback rows "first option" / "first unit" are left out when other rows exist.
  I4  an option's engine numbers are printed as the payload has them: its AP (`[2AP]`), its echo price (`[3 echo`),
      its point (`@(x,z)`).
  I5  the reply names its seat (`you (<seat>)` in the head line of a full view) and relays the payload's prompt (an
      ASKED line holding its text).
  I6  engine facts in a full view match the payload: every unit's `hp N/M` on its own line, the head line's mastery,
      echo, deck and the enemy's hand size and deck; a decision's AT STAKE line its unit, hp, worth and damage.
  I7  no hidden information: no card of the opponent's hand at that moment (its own recorded view) unless this
      seat's payload names it (`secret`); no Hard-bot plan marker (`planned E2`); no opponent answer to a hand-gated
      prompt (`[OPP] swift_reaction -> ...`); no line private to the other seat. Three planted fixtures carry those
      lines (the Lua side drops them first, so no recorded payload has one); the seat's OWN private lines are relayed.
  I8  no block line (an unindented line over 30 characters) twice in one reply; no Lua table address.
  I9  the golden text of every fixture and sequence reply (tests/fixtures/recorded_golden.json.xz). After a deliberate
      change: AGENT_BRIDGE_REGOLD=1 python -m unittest scripts.agent_bridge.tests.test_recorded_prompts
      (or `python scripts/agent_bridge/record_fixtures.py golden`); the budgets of test_reply_budget are rewritten too.

What it cannot see: act replies (a plan's outcome needs the game side to move), helper replies, the mod adapter's
NOTICE lines, events the game side gives between decisions (only the decision's own events are replayed), a payload
shape the recorded games never produced (live02's `relentless_surge` is in a mod trail only), and Lua-side changes
(the payloads are frozen: re-extract to follow the game side).
"""

from __future__ import annotations

import difflib
import functools
import os
import re
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import record_fixtures as rf  # noqa: E402
from core import DEAD_LABELS, HAND_GATED, _num  # noqa: E402

OPT_SPLIT = re.compile(r" \| (?=[^\s|=]+=)")
TABLE_ADDR = re.compile(r"\btable: (?:0x)?[0-9a-fA-F]{6,}")


@functools.lru_cache(maxsize=1)
def data() -> dict:
    return rf.load()


@functools.lru_cache(maxsize=1)
def rendered() -> dict:
    """fixture id -> {"full": (text, answers), "update": (text, answers)}; sequence key -> [(type, text, auto)]."""
    out = {}
    for fx in data()["fixtures"]:
        out[fx["id"]] = {"full": rf.render_full(fx), "update": rf.render_update(fx)}
    for seq in data()["sequences"]:
        out[f"seq:{seq['game']}-{seq['seat']}"] = rf.render_sequence(seq)
    return out


def options_line(text: str) -> str | None:
    return next((ln for ln in text.split("\n") if ln.startswith("OPTIONS: ")), None)


def option_entries(line: str) -> dict:
    """code -> its printed entry."""
    out = {}
    for part in OPT_SPLIT.split(line[len("OPTIONS: ") :]):
        code, _, rest = part.partition("=")
        out.setdefault(code, []).append(rest)
    return out


def offered(d: dict) -> list:
    opts = d.get("options") or []
    return [
        o for o in opts if not (len(opts) > 1 and str(o.get("label")).strip().lower() in DEAD_LABELS)
    ]  # I3 fold rule


def shown(text: str, d: dict) -> bool:
    return re.search(rf"(?m)^DECISION #\d+ {re.escape(str(d.get('type')))}(?: |$)", text) is not None


def shown_no(text: str, d: dict) -> int | None:
    """S180: the number the reply shows decision `d` under (its header line), or None."""
    m = re.search(rf"(?m)^DECISION #(\d+) {re.escape(str(d.get('type')))}(?: |$)", text)
    return int(m.group(1)) if m else None


def check_reply(tc: unittest.TestCase, fx: dict, kind: str, text: str, answers: list) -> None:
    d = fx["decision"]
    v = fx["view"]
    seat = fx["seat"]
    codes = [str(o.get("code")) for o in d.get("options") or []]
    # I2
    if answers:
        tc.assertFalse(shown(text, d), "a decision the bridge answered itself is not shown")
        for a in answers:
            tc.assertIn(str(a["code"]), codes, f"the bridge answered with a code the payload did not offer: {a}")
    else:
        head = f" {d.get('type')}" + (f" unit {d['unit']}" if d.get("unit") else "")
        n = shown_no(text, d)
        tc.assertIsNotNone(n, "I2: the decision header")
        tc.assertIn(f"DECISION #{n}{head}", text, "I2: the decision header")
        if kind == "full":
            tc.assertEqual(n, 1, "I2: a fresh seat's first decision is #1 (S180)")
        # I3 / I4
        line = options_line(text)
        tc.assertIsNotNone(line, "I3: an OPTIONS line")
        ent = option_entries(line)
        want = offered(d)
        for o in want:
            c = str(o.get("code"))
            tc.assertIn(c, ent, f"I3: option {c} ({o.get('label')}) is not listed")
            tc.assertEqual(len(ent[c]), 1, f"I3: option {c} is listed {len(ent[c])} times")
            e = ent[c][0]
            if o.get("ap") is not None:
                tc.assertIn(f"[{o['ap']}AP]", e, f"I4: option {c}'s AP")
            pr = o.get("price")
            if isinstance(pr, int | float) and not isinstance(pr, bool):
                tc.assertIn(f"[{_num(pr)} echo", e, f"I4: option {c}'s echo price")
            if o.get("x") is not None and o.get("z") is not None:
                tc.assertIn(f"@({_num(o['x'])},{_num(o['z'])})", e, f"I4: option {c}'s point")
        extra = set(ent) - {str(o.get("code")) for o in want}
        tc.assertFalse(extra, f"I3: listed codes the payload did not offer: {sorted(extra)}")
        # I5 prompt
        if d.get("prompt"):
            asked = [ln for ln in text.split("\n") if ln.startswith("ASKED: ")]
            tc.assertTrue(asked and str(d["prompt"])[:40] in asked[0], "I5: the prompt is relayed in ASKED")
        # I6 stakes
        st = d.get("stakes")
        if isinstance(st, dict) and st.get("unit"):
            at = next((ln for ln in text.split("\n") if ln.startswith("AT STAKE: ")), "")
            tc.assertIn(f"{st['unit']} hp {_num(st.get('hp'))}, worth {_num(st.get('worth'))}", at, "I6: AT STAKE")
            dmg = st.get("damage")
            dmg = dmg.get("damage") if isinstance(dmg, dict) else dmg
            if isinstance(dmg, int | float) and not isinstance(dmg, bool) and not st.get("damage_prevented"):
                tc.assertIn(f", damage {_num(dmg)}", at, "I6: AT STAKE damage")
    # I5 seat / I6 view facts (a full view)
    if kind == "full" and not answers:
        lines = text.split("\n")
        me, op = v.get("me") or {}, v.get("opp") or {}
        win = v.get("win_at") or 40
        headl = next((ln for ln in lines if re.match(r"^R\d+ ", ln)), "")
        tc.assertIn(f"you ({seat})", headl, "I5: the head line names the seat")
        tc.assertIn(f"mastery {me.get('mastery')}/{win} echo {me.get('echo')} deck {me.get('deck')}", headl, "I6")
        tc.assertIn(f"hand {op.get('hand_size')} deck {op.get('deck')}", headl, "I6: the enemy's hand and deck")
        for u in v.get("units") or []:
            hp = f"hp {_num(u.get('hp'))}/{_num(u.get('max_hp'))}"
            tc.assertTrue(
                any(ln.startswith(f"{u['id']} ") and hp in ln for ln in lines), f"I6: {u['id']} {hp} not on its line"
            )
    # I7 hidden information
    other = rf.OTHER.get(seat, "")
    for c in fx.get("secret") or []:
        tc.assertIsNone(re.search(rf"(?<![\w']){re.escape(c)}(?![\w'])", text), f"I7: the enemy's hand card {c!r}")
    tc.assertIsNone(re.search(r"\bplanned [ME]\d+\b", text), "I7: the bot's plan marker")
    tc.assertIsNone(re.search(r"\[OPP\] (?:" + "|".join(map(re.escape, HAND_GATED)) + r") ->", text), "I7: gated")
    tc.assertNotIn(f"[private {other}]", text, "I7: a line private to the other seat")
    tc.assertNotIn("PLANTED: the enemy looks", text, "I7: the planted private line")
    for e in d.get("events") or []:
        m = re.match(rf"^\[private {seat}\] (.{{20}})", str(e))
        if m and not answers:
            tc.assertIn(m.group(1), text, "I7: the seat's own private line is relayed")
    # I8
    blocks = [ln for ln in text.split("\n") if len(ln) > 30 and not ln.startswith(" ")]
    dup = {ln for ln in blocks if blocks.count(ln) > 1}
    tc.assertFalse(dup, f"I8: a block line twice: {sorted(dup)[:1]}")
    tc.assertIsNone(TABLE_ADDR.search(text), "I8: a Lua table address")


def golden_diff(old: str, new: str, name: str, limit: int = 60) -> str:
    diff = list(difflib.unified_diff(old.split("\n"), new.split("\n"), f"golden {name}", f"now {name}", lineterm=""))
    more = f"\n... {len(diff) - limit} more diff lines" if len(diff) > limit else ""
    return "\n".join(diff[:limit]) + more


def regen() -> bool:
    return os.environ.get(rf.REGEN_ENV) == "1"


class TestRecordedPrompts(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        if regen():
            rf.write_golden(data())

    def test_coverage(self):
        """Every decision type the recorded games produced has a fixture; the planted ones are there."""
        have = {fx["type"] for fx in data()["fixtures"]}
        self.assertEqual(set(data()["types_seen"]) - have, set())
        self.assertEqual(
            {fx.get("planted") for fx in data()["fixtures"]} - {None}, {"opp_gated", "private_other", "planned_label"}
        )

    def test_invariants(self):
        for fx in data()["fixtures"]:
            for kind in ("full", "update"):
                text, answers = rendered()[fx["id"]][kind]
                with self.subTest(fixture=fx["id"], kind=kind):
                    check_reply(self, fx, kind, text, answers)

    def test_sequences(self):
        for seq in data()["sequences"]:
            rows = rendered()[f"seq:{seq['game']}-{seq['seat']}"]
            self.assertEqual(len(rows), len(seq["steps"]))
            # S180: the numbers a seat reads along its game: 1, 2, 3 ... one per decision shown, never skipping
            nos = [shown_no(text, st["decision"]) for st, (_ty, text, answers) in zip(seq["steps"], rows, strict=True)]
            nos = [n for n, (_t, _x, a) in zip(nos, rows, strict=True) if not a]
            self.assertEqual(nos, list(range(1, len(nos) + 1)), f"{seq['game']}-{seq['seat']}")
            for st, (_ty, text, answers) in zip(seq["steps"], rows, strict=True):
                fx = {"decision": st["decision"], "view": st["view"], "seat": seq["seat"], "secret": []}
                with self.subTest(seq=f"{seq['game']}-{seq['seat']}", decision=st["decision"].get("id")):
                    check_reply(self, fx, "update", text, answers)

    def test_golden(self):
        gold = rf.load_golden()
        self.assertTrue(gold, f"no golden file: run with {rf.REGEN_ENV}=1")
        bad = []
        for fx in data()["fixtures"]:
            for kind in ("full", "update"):
                new = rendered()[fx["id"]][kind][0]
                old = (gold.get(fx["id"]) or {}).get(kind)
                if old != new:
                    bad.append(golden_diff(old or "", new, f"{fx['id']} {kind}"))
        for seq in data()["sequences"]:
            key = f"seq:{seq['game']}-{seq['seat']}"
            for i, (_ty, new, _a) in enumerate(rendered()[key]):
                was = gold.get(key) or []
                old = was[i] if i < len(was) else None
                if old != new:
                    bad.append(golden_diff(old or "", new, f"{key} step {i}"))
        if bad:
            self.fail(
                f"{len(bad)} replies differ from the golden texts (a deliberate change: {rf.REGEN_ENV}=1):\n\n"
                + "\n\n".join(bad[:5])
                + (f"\n\n... and {len(bad) - 5} more" if len(bad) > 5 else "")
            )


if __name__ == "__main__":
    unittest.main()
