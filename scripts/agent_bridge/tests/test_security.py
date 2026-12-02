"""Security of the agent bridge: an agent's or a player's text never runs as Lua in the game process, raw answer
values are checked before they are sent, and the local control endpoint refuses what a web page could send.

    python -m unittest discover -s scripts/agent_bridge/tests -v
"""

from __future__ import annotations

import json
import os
import socket
import subprocess
import sys
import tempfile
import time
import unittest
import urllib.error
import urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
from adapter import BadValue, ConsoleAdapter, check_value  # noqa: E402
from core import Core  # noqa: E402

PAYLOAD = "]==] os.exit() --[==["


class TestValues(unittest.TestCase):
    def test_answer_values_are_checked(self):
        self.assertEqual(check_value("end"), "end")
        self.assertEqual(
            check_value({"action": "move", "destination": [1, 2]}), {"action": "move", "destination": [1.0, 1.1, 2.0]}
        )
        self.assertEqual(
            check_value({"action": "spell", "card_name": "Valorous Command"})["card_name"], "Valorous Command"
        )
        for bad in (
            PAYLOAD,
            {"action": "spell", "card_name": PAYLOAD},
            {"action": "attack", "target_id": "E1\nos.exit()"},
            {"action": "move", "destination": [1, float("nan")]},
            {"action": "move", "destination": "1,2"},
            {"action": "lua", "card_name": "x"},
            {"code": "os.exit()"},
            {"action": "move", "destination": [True, 1]},
            [1, 2],
        ):
            with self.assertRaises(BadValue, msg=repr(bad)):
                check_value(bad)


class TestNoLuaInjection(unittest.TestCase):
    """A real console game: the payload travels as data and the console keeps running."""

    @classmethod
    def setUpClass(cls):
        cls.ad = ConsoleAdapter(seed=3)
        cls.ad.start()
        cls.core = Core(cls.ad)

    @classmethod
    def tearDownClass(cls):
        cls.ad.stop()

    def alive(self):
        self.assertIsNone(self.ad.proc.poll(), "the console process is still running")
        d = self.ad.decision(30)
        self.assertIn(d.get("status"), ("decision", "waiting", "over"))
        return d

    def test_payload_in_a_request_field_is_data(self):
        r = self.ad._call({"op": "decision", "note": PAYLOAD}, 30)
        self.assertIsNotNone(r)
        self.alive()

    def test_payload_as_an_option_code_is_refused_as_data(self):
        d = self.alive()
        r = self.ad.answer(d["id"], code=PAYLOAD, timeout_s=30)
        self.assertIn("no option", str(r.get("error")))
        self.alive()

    def test_payload_in_a_plan_step_is_refused_and_nothing_runs(self):
        self.core.wait_for_turn(30)
        out = self.core.act([f"cast {PAYLOAD}", {"value": {"action": "spell", "card_name": PAYLOAD}}])
        self.assertTrue("STOPPED" in out or "REFUSED" in out, out[:300])
        out = self.core.act([{"value": {"action": "spell", "card_name": PAYLOAD}}])
        self.assertIn("nothing was sent", out)
        self.alive()


def free_port() -> int:
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    p = s.getsockname()[1]
    s.close()
    return p


class TestEndpoint(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.mkdtemp(prefix="agent_bridge_sec_")
        cls.token_file = Path(cls.tmp) / "token"
        cls.port = free_port()
        cls.srv = subprocess.Popen(
            [
                sys.executable,
                str(HERE / "cli.py"),
                "--port",
                str(cls.port),
                "--token-file",
                str(cls.token_file),
                "serve",
                "--no-game",
            ],
            stdout=subprocess.PIPE,
            text=True,
        )
        cls.srv.stdout.readline()
        cls.srv.stdout.readline()
        for _ in range(50):
            if cls.token_file.exists():
                break
            time.sleep(0.1)
        cls.token = cls.token_file.read_text(encoding="utf-8").strip()

    @classmethod
    def tearDownClass(cls):
        cls.post({"fn": "stop"})
        cls.srv.wait(timeout=20)

    @classmethod
    def post(cls, body, headers=None, raw=None):
        h = {"Content-Type": "application/json", "Authorization": f"Bearer {cls.token}"}
        if headers is not None:
            h = headers
        req = urllib.request.Request(
            f"http://127.0.0.1:{cls.port}/",
            data=raw if raw is not None else json.dumps(body).encode(),
            headers=h,
            method="POST",
        )
        try:
            with urllib.request.urlopen(req, timeout=30) as r:
                return r.status, r.read().decode()
        except urllib.error.HTTPError as e:
            return e.code, e.read().decode()

    def test_token_file_is_private_and_fresh(self):
        self.assertGreaterEqual(len(self.token), 40)
        if os.name == "posix":
            self.assertEqual(self.token_file.stat().st_mode & 0o077, 0)

    def test_refusals(self):
        ok = {"Content-Type": "application/json", "Authorization": f"Bearer {self.token}"}
        cases = [
            ({"fn": "rules"}, {"Content-Type": "application/json"}, 401),
            ({"fn": "rules"}, {"Content-Type": "application/json", "Authorization": "Bearer wrong"}, 401),
            ({"fn": "rules"}, dict(ok, Origin="https://example.com"), 403),
            ({"fn": "rules"}, dict(ok, **{"Content-Type": "text/plain"}), 415),
            ({"fn": "__import__"}, ok, 400),
            ({"fn": "start_game", "args": {"seed": 1, "lua": "os.exit()"}}, ok, 400),
            ({"fn": "start_game", "args": {"my_seeker": PAYLOAD}}, ok, 400),
        ]
        for body, headers, want in cases:
            code, text = self.post(body, headers)
            self.assertEqual(code, want, (body, headers, text))
            self.assertIn("refused", text)
        code, text = self.post({"fn": "rules", "args": {"topic": "engagement"}}, ok)
        self.assertEqual(code, 200)
        self.assertIn("ngage", text)


if __name__ == "__main__":
    unittest.main()
