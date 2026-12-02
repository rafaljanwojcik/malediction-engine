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

import functools
import json
import os
import sys
import unittest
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


if __name__ == "__main__":
    unittest.main()
