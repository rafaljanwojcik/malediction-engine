"""Agent bridge end-to-end check: one full console game played through the CLI by a scripted pilot that always
takes the built-in bot's first option (option 1; the next one after a refusal).

    python scripts/agent_bridge/selftest_game.py [--seed 3] [--port 8766] [--max-calls 4000]

Prints one JSON line: the result, agent wake-ups, auto-answers, steps, refusals, view sizes, wall time.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
import tempfile
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
CLI = str(HERE / "cli.py")


def cli(port: int, *args: str) -> str:
    p = subprocess.run(
        [sys.executable, CLI, "--port", str(port), *args], capture_output=True, text=True, encoding="utf-8"
    )
    return p.stdout


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--seed", type=int, default=3)
    ap.add_argument("--port", type=int, default=8766)
    ap.add_argument("--max-calls", type=int, default=4000)
    ap.add_argument("--my-seeker", default="sigrith")
    ap.add_argument("--bot-seeker", default="thundersteps")
    args = ap.parse_args(argv)
    t0 = time.time()
    # its own token file, not the user's
    os.environ["AGENT_BRIDGE_TOKEN_FILE"] = str(Path(tempfile.mkdtemp(prefix="agent_bridge_e2e_")) / "token")
    srv = subprocess.Popen(
        [
            sys.executable,
            CLI,
            "--port",
            str(args.port),
            "serve",
            "--seed",
            str(args.seed),
            "--my-seeker",
            args.my_seeker,
            "--bot-seeker",
            args.bot_seeker,
        ],
        stdout=subprocess.PIPE,
        text=True,
        encoding="utf-8",
    )
    # the host prints its start line, then the serving line
    for _ in range(2):
        line = srv.stdout.readline()
        if not line:
            raise SystemExit("the host did not start")
    calls, over, waits = 0, None, 0
    reply = cli(args.port, "wait")
    calls += 1
    while calls < args.max_calls:
        if "GAME OVER" in reply:
            over = reply[reply.index("GAME OVER") :].splitlines()[0]
            break
        if "STATUS: waiting" in reply and "DECISION #" not in reply:
            waits += 1
            reply = cli(args.port, "wait")
            calls += 1
            continue
        if calls % 40 == 0:
            cli(args.port, "state")  # a full view now and then: its size is measured
        code = 1
        reply = cli(args.port, "act", str(code))
        calls += 1
        if reply.startswith("STOPPED at step 1") and "with '!'" in reply.splitlines()[0]:
            # round 9: the bridge stopped a flagged move (Overwatch, a free hit, Hazardous ...); the scripted pilot
            # takes the bot's option anyway, as an agent would with 'N!'
            reply = cli(args.port, "act", f"{code}!")
            calls += 1
        while "REFUSED" in reply and calls < args.max_calls:
            m = re.findall(r"(\d+)=", reply.split("OPTIONS:")[-1])
            code += 1
            if str(code) not in m:
                break
            reply = cli(args.port, "act", str(code))
            calls += 1
    summary = json.loads(cli(args.port, "summary") or "{}")
    cli(args.port, "stop")
    srv.wait(timeout=30)
    print(
        json.dumps(
            {"over": over, "calls": calls, "waiting_replies": waits, "wall_s": round(time.time() - t0, 1), **summary}
        )
    )
    return 0 if over else 1


if __name__ == "__main__":
    sys.exit(main())
