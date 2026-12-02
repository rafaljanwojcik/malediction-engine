"""S178 round 5: run a Lua script under Lua 5.2 (lupa's bundled runtime) with its command-line `arg`, so the mod-link
probe's game host runs the Lua MoonSharp follows (the `lua` on PATH may be 5.4, whose float text, "15.0" for 15, the mod
never prints). Its io (stdin lines, stdout writes) is the process's own.

    python scripts/agent_bridge/lua52_host.py <script.lua> [args...]
"""

from __future__ import annotations

import sys
import time


def main() -> None:
    from lupa import lua52

    script, args = sys.argv[1].replace("\\", "/"), sys.argv[2:]
    L = lua52.LuaRuntime(unpack_returned_tuples=True)
    t = L.table_from(args)
    t[0] = script
    L.globals().arg = t
    # (round 6, P1) a fine wall clock for the native timers (lupa's os.clock ticks in whole ms on Windows)
    L.globals().__hires_clock = time.perf_counter
    L.eval("function(p) return dofile(p) end")(script)


if __name__ == "__main__":
    main()
