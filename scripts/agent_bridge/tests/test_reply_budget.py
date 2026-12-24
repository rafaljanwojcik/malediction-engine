"""Probe B: the reply-size budget.

For every decision type of the recorded fixture set (record_fixtures.type_key: the placement / drop prompts' piece
suffix folded) the largest rendered reply, `full` (a fresh seat's first reply) and `update` (after the step before),
is pinned in tests/fixtures/reply_budget.json at its measured size plus 10%. The whole-seat sequences (one seat of
v44 and of v43, every decision the recorded core rendered, as wait replies) pin their total and their characters per
decision shown (the owner's efficiency metric is tokens per step; tokens ~ characters / 4).

A reply that grows past its budget fails with its type, the size measured when the budget was set and the size now.
A deliberate change (or a shrink to lock in): AGENT_BRIDGE_REGOLD=1 python -m unittest
scripts.agent_bridge.tests.test_reply_budget (it rewrites the golden texts of test_recorded_prompts too), or
`python scripts/agent_bridge/record_fixtures.py golden`.

The size table (the biggest reply types and line kinds with their share): `python
scripts/agent_bridge/record_fixtures.py table`, or AGENT_BRIDGE_SIZE_TABLE=1 with this test.

What it cannot see: act replies and helper replies (not replayed), a type no recorded game raised, growth that only
shows in a long game's later rounds beyond the two pinned sequences.
"""

from __future__ import annotations

import copy
import functools
import json
import os
import sys
import unittest
import unittest.mock
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import record_fixtures as rf  # noqa: E402


@functools.lru_cache(maxsize=1)
def measured() -> dict:
    return rf.measure(rf.load())


class TestReplyBudget(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        if os.environ.get(rf.REGEN_ENV) == "1":
            rf.write_golden()
        cls.budget = json.loads(rf.BUDGET.read_text(encoding="utf-8"))

    def test_every_type_has_a_budget(self):
        now, pinned = set(measured()["sizes"]), set(self.budget["types"])
        self.assertEqual(now - pinned, set(), f"types with no budget ({rf.REGEN_ENV}=1 pins them)")
        self.assertEqual(pinned - now, set(), "budgets of types the fixtures no longer have")

    def test_type_budgets(self):
        over = []
        for ty, sz in sorted(measured()["sizes"].items()):
            b = self.budget["types"].get(ty)
            if not b:
                continue
            was = self.budget["measured"].get(ty, {})
            for kind in ("full", "update"):
                if sz[kind] > b[kind]:
                    over.append(
                        f"{ty} ({kind}): {was.get(kind)} chars when pinned -> {sz[kind]} now "
                        f"(budget {b[kind]}; ~{was.get(kind, 0) // 4} -> ~{sz[kind] // 4} tokens)"
                    )
        if over:
            self.fail("replies past their budget:\n  " + "\n  ".join(over))

    def test_sequence_budgets(self):
        over = []
        for key, sq in sorted(measured()["sequences"].items()):
            b = self.budget["sequences"].get(key)
            self.assertIsNotNone(b, f"no budget for the sequence {key}")
            was = b["measured"]
            if sq["per_step"] > b["per_step"]:
                over.append(
                    f"{key} per step: {was['per_step']} chars when pinned -> {sq['per_step']} now (budget "
                    f"{b['per_step']}; ~{was['per_step'] / 4:.0f} -> ~{sq['per_step'] / 4:.0f} tokens a step)"
                )
            if sq["chars"] > b["chars"]:
                over.append(f"{key} total: {was['chars']} -> {sq['chars']} chars (budget {b['chars']})")
            self.assertEqual(sq["steps"], was["steps"], f"{key}: the number of decisions shown changed")
        if over:
            self.fail("sequences past their budget:\n  " + "\n  ".join(over))

    @unittest.skipUnless(os.environ.get("AGENT_BRIDGE_SIZE_TABLE") == "1", "the size table: AGENT_BRIDGE_SIZE_TABLE=1")
    def test_print_size_table(self):
        for seq in rf.load()["sequences"]:
            rows = [(ty, t) for ty, t, a in rf.render_sequence(seq) if not a]
            print(f"\n== {seq['game']} {seq['seat']}\n" + rf.size_table(rows))


class TestDefeatFiguresBudget(unittest.TestCase):
    """S275 (docs/dev/agent_bridge.md "Defeat figures"): one unit's menu carrying the husk clause (A, the Lua side's
    EXPOSURE text in its longest form), the no-roll tail (B) and the forced-movement tail (C) at once stays inside its
    type's budget, the full reply and the update after it, and (fix round 2, figures_verify2 finding 3) what the three
    add to the same reply without them stays under GROWTH: the type's budget is far above this fixture's reply, so
    only the growth sees a clause that gets longer. The recorded fixtures above carry none of the three."""

    # the longest form of the A clause the Lua side writes (AB.husk_left_words: three named, the rest counted, a
    # paused activation, an attacker instead of attacking with the kill then, the deniers short; the floored loss)
    A = (
        ", and the husk it leaves where it stands (its Last Wail may move it first): E1 (instead of attacking: the kill "
        "is then 36%) or E2 (by straight-line distance, with its paused activation's AP left) or E3 (+2 more) can "
        "claim it this End Phase (+10) (M2 and M5 cannot deny them all): swing 27 (you lose only 3 at your mastery)"
    )
    # measured with A above: the three add 728 characters to the full reply (6,610 against 5,882) and 404 to the
    # update (2,265 against 1,861: the trait, unchanged, is not printed again); caps with about 150 characters of
    # headroom, so a clause a few hundred characters longer goes red
    GROWTH = {"full": 880, "update": 550}

    def _replies(self, with_parts: bool) -> tuple[str, str]:
        """The full reply and the update after it for b4p_s18 R5's M1 menu, with the three parts or without any."""
        sys.path.insert(0, str(Path(__file__).resolve().parent))
        import core as C  # noqa: PLC0415
        import test_defeat_figures as T  # noqa: PLC0415

        v, deck = T.case("b4p_s18_R5_M1")
        u = T.unit(v, "M1")
        # (the run-4 record's "this round and their next activations" reads "each of ..." in today's Lua text)
        t = u["exposure"]["text"].replace(": this round and", ": each of this round and")
        u["exposure"] = {"text": t + (self.A if with_parts else "")}
        if with_parts:
            # b4p_s5's real "only denier" trait (M3 there), on M1
            v5, _ = T.case("b4p_s5_R4_M3")
            lone = next(t for t in T.unit(v5, "M3")["traits"] if C.ONLY_DENIER.match(str(t)))
            u["traits"] = [*list(u.get("traits") or []), "M1" + str(lone)[2:]]
        th = C._lookup_module("threats")
        real = th.unit_facts
        kb = {"kind": "table", "card": "Momentum Weaver", "where": "Knockback 5", "text": "When it scores a hit, push."}
        srcs = [dict(kb, unit=e) for e in ("E2", "E3", "E8")]

        def facts(uid, d, view):
            f = real(uid, d, view)
            if f is not None and uid == "M1":
                if with_parts:
                    f = dict(f, facts=dict(f["facts"], forced={"now": srcs, "depends": []}))
                else:
                    f = dict(f, facts={k: x for k, x in f["facts"].items() if k not in ("no_roll", "forced")})
            return f

        with unittest.mock.patch.object(th, "unit_facts", facts):
            c = T.core_for(v, deck)
            full = c._render(T.menu(1, "M1", v["round"]), full=True)
            # the next round, every unit's figures changed: the update carries the three again
            v2 = copy.deepcopy(v)
            v2["round"] = v["round"] + 1
            for w in v2["units"]:
                if isinstance(w.get("exposure"), dict):
                    w["exposure"] = {"text": w["exposure"]["text"].replace("together kill", "together kill about")}
            c.adapter.view_data = v2
            upd = c._render(T.menu(2, "M1", v2["round"]), full=False, asked=True)
        return full, upd

    def test_a_b_and_c_together(self):
        env = unittest.mock.patch.dict(os.environ, {})
        env.start()
        self.addCleanup(env.stop)
        for k in ("AGENT_BRIDGE_LOOKUPS", "AGENT_BRIDGE_HINTS_OFF"):
            os.environ.pop(k, None)
        budget = json.loads(rf.BUDGET.read_text(encoding="utf-8"))["types"]["action_choose_action"]
        full, upd = self._replies(True)
        base_full, base_upd = self._replies(False)
        import core as C  # noqa: PLC0415

        for part in (self.A, C.NR_SAY, "; forced movement can take it off: E2 Knockback 5 (+2 more)"):
            self.assertIn(part, full)
            self.assertNotIn(part, base_full)
        for part in (self.A, C.NR_SAY):
            self.assertIn(part, upd)
            self.assertNotIn(part, base_upd)
        # (the trait did not change: the update does not print it again)
        self.assertNotIn("; forced movement", upd)
        self.assertLessEqual(len(full), budget["full"], f"full reply {len(full)} chars, budget {budget['full']}")
        self.assertLessEqual(len(upd), budget["update"], f"update {len(upd)} chars, budget {budget['update']}")
        grown = {"full": len(full) - len(base_full), "update": len(upd) - len(base_upd)}
        for k, cap in self.GROWTH.items():
            self.assertLessEqual(grown[k], cap, f"the three add {grown[k]} chars to the {k} reply, cap {cap}")


class TestDeployOverlapBudget(unittest.TestCase):
    """The recorded fixtures above hold no deploy_place menu with `excludes` (the verifier: the pinned deploy size did
    not move when per-option overlap tags added ~1,000 characters a menu). The recorded run-5 menu of Griza seed 10
    (tests/fixtures/deploy_excludes_n5p_s10.json, 21 options, 49 overlapping pairs): its overlap facts are ONE
    NOT TOGETHER line, and what they add to the reply is capped. Measured: 267 characters added (2,944 against
    2,677); the per-option tags added 544; the line is cut past 300 characters."""

    GROWTH = 340

    def _reply(self, with_excludes: bool) -> str:
        sys.path.insert(0, str(Path(__file__).resolve().parent))
        from core import Core  # noqa: PLC0415
        from test_core import Fake  # noqa: PLC0415

        d = json.loads(
            (Path(__file__).resolve().parent / "fixtures" / "deploy_excludes_n5p_s10.json").read_text("utf-8")
        )
        dec = copy.deepcopy(d["decision"])
        if not with_excludes:
            for o in dec["options"]:
                o.pop("excludes", None)
        return Core(Fake([dec])).wait_for_turn(1)

    def test_one_line_and_its_growth(self):
        full, base = self._reply(True), self._reply(False)
        # S292 fix round (C9): the deploy help block names the line (`NOT TOGETHER`) too; the pairs are ONE line
        self.assertEqual(sum(1 for ln in full.splitlines() if ln.startswith("NOT TOGETHER (bases overlap): ")), 1)
        self.assertEqual(full.count("NOT TOGETHER"), 2)
        self.assertNotIn("not with", full)
        budget = json.loads(rf.BUDGET.read_text(encoding="utf-8"))["types"]["deploy_place"]["full"]
        self.assertLessEqual(len(full), budget)
        self.assertLessEqual(len(full) - len(base), self.GROWTH, f"{len(full)} against {len(base)} without")


if __name__ == "__main__":
    unittest.main()
