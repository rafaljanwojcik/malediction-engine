"""Play console server: holds one console.lua game and feeds it Lua chunks dropped into <dir>/cmd.

Start (detached):  python scripts/play_console/server.py <game dir> p1=sigrith:hard p2=liena:hard me=player1 seed=31
Send a command:    python scripts/play_console/c.py <game dir> "go() show(true) map()"
Stop:              create an empty file <game dir>/stop
See docs/dev/play_console.md.
"""

import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]


def main() -> None:
    d = Path(sys.argv[1]).resolve()
    (d / "cmd").mkdir(parents=True, exist_ok=True)
    (d / "out").mkdir(parents=True, exist_ok=True)
    err = open(d / "lua_err.txt", "w", encoding="utf-8")  # noqa: SIM115 (held for the child process)
    proc = subprocess.Popen(
        ["lua", str(HERE / "console.lua"), ROOT.as_posix(), d.as_posix(), *sys.argv[2:]],
        stdin=subprocess.PIPE,
        stdout=err,
        stderr=err,
        cwd=str(ROOT),
        text=True,
    )
    (d / "pid.txt").write_text(str(proc.pid))
    done = set()
    while proc.poll() is None:
        if (d / "stop").exists():
            proc.kill()
            break
        for f in sorted((d / "cmd").glob("*.lua"), key=lambda x: int(x.stem)):
            if f.stem in done:
                continue
            done.add(f.stem)
            proc.stdin.write(f"{f.stem} {f.as_posix()}\n")
            proc.stdin.flush()
        time.sleep(0.05)
    (d / "dead").write_text(str(proc.returncode))


if __name__ == "__main__":
    main()
