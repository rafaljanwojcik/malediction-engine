"""The MCP server (stdio) driven by a client: the legacy handshake, the modern probe, the tools on a real console
game for a few turns, resources, prompts and the error paths.

    python -m unittest discover -s scripts/agent_bridge/tests -v
"""

from __future__ import annotations

import json
import subprocess
import sys
import unittest
from pathlib import Path

SERVER = Path(__file__).resolve().parents[1] / "mcp_server.py"


class Client:
    def __init__(self):
        self.p = subprocess.Popen(
            [sys.executable, str(SERVER)],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            encoding="utf-8",
        )
        self.n = 0

    def request(self, method, params=None):
        self.n += 1
        msg = {"jsonrpc": "2.0", "id": self.n, "method": method}
        if params is not None:
            msg["params"] = params
        self.p.stdin.write(json.dumps(msg) + "\n")
        self.p.stdin.flush()
        line = self.p.stdout.readline()
        reply = json.loads(line)
        assert reply["id"] == self.n, reply
        return reply

    def notify(self, method):
        self.p.stdin.write(json.dumps({"jsonrpc": "2.0", "method": method}) + "\n")
        self.p.stdin.flush()

    def call(self, name, args=None):
        r = self.request("tools/call", {"name": name, "arguments": args or {}})
        return r["result"]

    def close(self):
        self.p.stdin.close()
        self.p.wait(timeout=60)


class TestMcp(unittest.TestCase):
    def test_modern_probe_and_errors(self):
        c = Client()
        try:
            meta = {
                "io.modelcontextprotocol/protocolVersion": "2026-07-28",
                "io.modelcontextprotocol/clientInfo": {"name": "test", "version": "0"},
            }
            r = c.request("server/discover", {"_meta": meta})
            self.assertIn("2026-07-28", r["result"]["supportedVersions"])
            self.assertIn("tools", r["result"]["capabilities"])
            r = c.request("tools/list", {"_meta": meta})
            self.assertEqual(r["result"]["resultType"], "complete")
            r = c.request(
                "tools/list", {"_meta": dict(meta, **{"io.modelcontextprotocol/protocolVersion": "1900-01-01"})}
            )
            self.assertEqual(r["error"]["code"], -32022)
            r = c.request("tools/call", {"name": "no_such_tool", "arguments": {}, "_meta": meta})
            self.assertEqual(r["error"]["code"], -32602)
            r = c.request("nope/nope", {"_meta": meta})
            self.assertEqual(r["error"]["code"], -32601)
        finally:
            c.close()

    def test_legacy_handshake_and_a_few_turns(self):
        c = Client()
        try:
            r = c.request(
                "initialize",
                {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "test", "version": "0"}},
            )
            self.assertEqual(r["result"]["protocolVersion"], "2025-06-18")
            self.assertIn("tools", r["result"]["capabilities"])
            c.notify("notifications/initialized")
            tools = {t["name"] for t in c.request("tools/list")["result"]["tools"]}
            self.assertTrue({"start_game", "wait_for_turn", "act", "state", "rules", "handbook", "concede"} <= tools)
            res = c.request("resources/list")["result"]["resources"]
            self.assertTrue(any(x["uri"] == "malediction://handbook" for x in res))
            txt = c.request("resources/read", {"uri": "malediction://handbook"})["result"]["contents"][0]["text"]
            self.assertIn("wait_for_turn", txt)
            pr = c.request("prompts/get", {"name": "briefing"})["result"]
            self.assertEqual(pr["messages"][0]["role"], "user")
            # a tool error (no game yet) is a tool result with isError, not a protocol error
            r = c.call("wait_for_turn")
            self.assertTrue(r["isError"])
            r = c.call("start_game", {"seed": 3})
            self.assertFalse(r["isError"], r)
            seen_menu = False
            for _ in range(30):
                w = c.call("wait_for_turn", {"timeout_s": 50})["content"][0]["text"]
                self.assertNotIn("error", w[:6])
                if "GAME OVER" in w:
                    break
                if "DECISION #" not in w:
                    continue
                seen_menu = seen_menu or "action_choose_action" in w
                a = c.call("act", {"plan": ["1"]})
                self.assertFalse(a["isError"], a)
                if seen_menu:
                    break
            self.assertTrue(seen_menu, "played on to an action menu")
            st = c.call("state", {"detail": "full"})["content"][0]["text"]
            self.assertIn("R1", st)
            done = c.call("concede")["content"][0]["text"]
            self.assertIn("wakeups", done)
        finally:
            c.close()


if __name__ == "__main__":
    unittest.main()
