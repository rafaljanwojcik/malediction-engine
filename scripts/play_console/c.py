"""Client: python c.py <game dir> "<lua chunk>"  (or - to read the chunk from stdin)."""

import sys
import time
from pathlib import Path

d = Path(sys.argv[1]).resolve()
code = sys.argv[2] if sys.argv[2] != "-" else sys.stdin.read()
nums = [int(f.stem) for f in (d / "cmd").glob("*.lua")]
n = max(nums, default=0) + 1
tmp = d / "cmd" / f"{n}.tmp"
tmp.write_text(code, encoding="utf-8")
tmp.rename(d / "cmd" / f"{n}.lua")
out = d / "out" / f"{n}.txt"
t0 = time.time()
while not out.exists():
    if (d / "dead").exists():
        print("SERVER DEAD", (d / "lua_err.txt").read_text(errors="replace")[-3000:])
        sys.exit(1)
    if time.time() - t0 > 540:
        print("TIMEOUT")
        sys.exit(2)
    time.sleep(0.05)
sys.stdout.reconfigure(encoding="utf-8", errors="replace")
print(out.read_text(encoding="utf-8", errors="replace"))
