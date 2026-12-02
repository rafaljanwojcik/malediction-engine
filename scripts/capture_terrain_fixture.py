"""Capture every seeker's terrain pieces live from TTS, in each piece's local frame.

For each seeker pair: drive Step 0 (setupVeteran -> seekers -> confirm), wait for the unpack (trays filled),
then for every tray piece record name, texture url, scale, rotation, normalized bounds size and the engine's own
probe footprint (Geometry.probe_footprint) un-rotated about its origin. Output: scripts/cache/terrain_fixture.json.
Then: python scripts/gen_terrain_fixture.py scripts/cache/terrain_fixture.json  (writes scripts/bot_match/terrain_fixture.lua).
Drives the live game (push resets TTS between pairs); TTS must be running with the bridge.
"""

import json
import os
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from tts_test_bridge import TTSBridge  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
# What a push reloads between pairs: the dev save when this checkout sits in the game's data folder,
# else the build folder (python scripts/build_lua.py --build-dir).
_SAVE = os.path.join(os.path.dirname(HERE), "Saves", "TS_Save_1.json")
PUSH_SOURCE = _SAVE if os.path.isfile(_SAVE) else os.path.join(os.path.dirname(HERE), "build", "global.lua")
_BRIDGE = None


def exq(code, timeout=30.0):
    """Run a Lua function body (use `return`) in the live game and get its result back through
    sendExternalMessage (bridge messageID 4). One bridge per process."""
    global _BRIDGE
    if _BRIDGE is None:
        _BRIDGE = TTSBridge()
    b = _BRIDGE
    b._start_listener()
    tag = "q%d" % int(time.time() * 1000)
    lua = (
        f"local __t = {{(function() {code} end)()}}; "
        f'sendExternalMessage({{qtag="{tag}", v=(#__t == 0 and "nil" or tostring(__t[1]))}})'
    )
    b._send({"messageID": 3, "guid": "-1", "script": lua})
    resp = b._wait_for_response(
        lambda m: m.get("messageID") == 4
        and isinstance(m.get("customMessage"), dict)
        and m["customMessage"].get("qtag") == tag,
        timeout=timeout,
    )
    if resp is None:
        errs = b._collect_errors()
        raise RuntimeError(f"exq failed: {errs[:1] or 'timeout'}")
    return resp["customMessage"].get("v")


def ex(code, timeout=12, tries=2):
    """exq that never raises: returns 'ERR ...' instead."""
    err = ""
    for _ in range(tries):
        try:
            return exq(code, timeout=timeout)
        except Exception as e:  # noqa: BLE001
            err = str(e)[:200]
            time.sleep(1)
    return "ERR " + err


def raise_tts():
    """Bring TTS to the front (a backgrounded TTS throttles exec)."""
    here = os.path.dirname(os.path.abspath(__file__))
    subprocess.run(
        [
            "powershell",
            "-ExecutionPolicy",
            "Bypass",
            "-File",
            os.path.join(here, "screenshot_tts.ps1"),
            "-Scale",
            "0.1",
            "-Out",
            os.path.join(here, "cache", "_raise.png"),
        ],
        capture_output=True,
    )


PAIRS = [
    ("sigrith", "auric"),
    ("thundersteps", "ingor"),
    ("vorendal", "morrida"),
    ("polinore", "londriel"),
    ("griza", "liena"),
]

DUMP = r"""
local out = {}
for _, pk in ipairs({"player1", "player2"}) do
  for key, e in pairs(State.terrain_trays[pk] or {}) do
    local obj = getObjectFromGUID(e.guid)
    local rec = { seat = pk, key = key, card_name = e.card_name, guid = e.guid }
    if obj then
      rec.name = obj.getName()
      local co = obj.getCustomObject and obj.getCustomObject() or {}
      rec.image = co.image
      local s = obj.getScale(); rec.scale = { s.x, s.y, s.z }
      local r = obj.getRotation(); rec.rot_y = r.y
      local b = obj.getBoundsNormalized(); rec.bounds = { b.size.x, b.size.z }
      local fp = Geometry.probe_footprint(e.guid, { resolution = 0.25 })
      if fp then
        local ox, oz = fp.origin[1], fp.origin[2]
        local rad = math.rad(-(fp.rotation_y or 0))
        local c, sn = math.cos(rad), math.sin(rad)
        local polys = {}
        for _, poly in ipairs(fp.polygons) do
          local p = {}
          for _, v in ipairs(poly) do
            local lx, lz = v[1] - ox, v[2] - oz
            p[#p + 1] = { math.floor((lx * c + lz * sn) * 1000 + 0.5) / 1000, math.floor((-lx * sn + lz * c) * 1000 + 0.5) / 1000 }
          end
          polys[#polys + 1] = p
        end
        rec.probe = { polygons = polys, rotation_y = fp.rotation_y }
      end
    end
    out[#out + 1] = rec
  end
end
return JSON.encode(out)
"""


def main():
    allrec = []
    for red, blue in PAIRS:
        print(
            ex('EngineMode.set_enabled(true); setupVeteran(Player.getPlayers()[1], "", "startPrecon"); return "mode"')
        )
        time.sleep(3)
        print(ex(f"onSeekerRed_{red}(); onSeekerBlue_{blue}(); onConfirmSeekers(); return 'seekers'"))
        for _ in range(60):
            time.sleep(2)
            st = ex(
                "local d = State.pending_decision; local n = 0; for _, pk in ipairs({'player1','player2'}) do "
                "for _ in pairs(State.terrain_trays[pk] or {}) do n = n + 1 end end; "
                "return tostring(d and d.type) .. '|' .. n"
            )
            if st.startswith("setup_ready"):
                break
        time.sleep(4)  # let the smooth moves settle so probes hit the resting pieces
        raw = ex(DUMP)
        recs = json.loads(raw)
        for r in recs:
            r["seeker"] = red if r["seat"] == "player1" else blue
        print(red, blue, len(recs), "pieces")
        allrec.extend(recs)
        # reload the pristine save for the next pair (push = Save & Play)
        raise_tts()
        subprocess.run(
            [
                "python",
                os.path.join(HERE, "tts_test_bridge.py"),
                "push",
                "--script",
                PUSH_SOURCE,
            ],
            capture_output=True,
            check=False,
        )
        time.sleep(8)
    out = os.path.join(os.path.dirname(os.path.abspath(__file__)), "cache", "terrain_fixture.json")
    os.makedirs(os.path.dirname(out), exist_ok=True)
    with open(out, "w", encoding="utf-8") as f:
        json.dump(allrec, f, indent=1)
    print("wrote", out, len(allrec))


if __name__ == "__main__":
    main()
