"""Capture every seeker's terrain pieces live from TTS, in each piece's local frame.

For each seeker pair: drive Step 0 (setupVeteran -> seekers -> confirm -> the Decks screen's confirm, both box decks),
wait for the unpack (setup_ready, trays filled; a pair that never gets there stops the run, nothing is written),
then for every tray piece record name, texture url, scale, rotation, normalized bounds size and the engine's own
probe footprint (Geometry.probe_footprint) un-rotated about its origin. Output: scripts/cache/terrain_fixture.json.
Then: python scripts/gen_terrain_fixture.py scripts/cache/terrain_fixture.json  (writes scripts/bot_match/terrain_fixture.lua).
Drives the live game (push resets TTS between pairs); TTS must be running with the bridge.

One new seeker only (Nar'Tak stage 15): capture just the pairs that hold it and keep just its seat, then merge it
into the committed fixture without touching the other seekers:

    python scripts/capture_terrain_fixture.py --seekers nartak --out scripts/cache/terrain_fixture_nartak.json
    python scripts/gen_terrain_fixture.py scripts/cache/terrain_fixture_nartak.json --keep-existing

A seeker that two pairs hold (the odd one out pairs with a seeker already captured) is kept from its first pair only.
"""

import argparse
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


# Step 0 (CLAUDE.md), one exec per step. Confirm Seekers opens the Decks screen (lua/decks_ui.lua): nothing unpacks
# until its decks are confirmed, and the trays stay empty. spec/s354_driver_sequences_spec.lua reads these strings out
# of this file and runs them against the engine: keep them in single quotes (one literal, or several in parentheses).
MODE_LUA = 'EngineMode.set_enabled(true); setupVeteran(Player.getPlayers()[1], "", "startPrecon"); return "mode"'
# @RED@ / @BLUE@: the pair's seeker keys
SEEKERS_LUA = 'onSeekerRed_@RED@(); onSeekerBlue_@BLUE@(); onConfirmSeekers(); return "seekers"'
# both halves on their box decks; the answer is the Decks screen's stage ("loading" or "start" once confirmed)
DECKS_LUA = (
    'if DecksUI and DecksUI.stage == "choose" then onConfirmDecks() end; '
    'return tostring(rawget(_G, "DecksUI") and DecksUI.stage)'
)
# pending decision | tray pieces | Decks screen stage
POLL_LUA = (
    "local d = State.pending_decision; local n = 0; "
    'for _, pk in ipairs({ "player1", "player2" }) do '
    "for _ in pairs(State.terrain_trays[pk] or {}) do n = n + 1 end end; "
    'return tostring(d and d.type) .. "|" .. n .. "|" .. tostring(rawget(_G, "DecksUI") and DecksUI.stage)'
)
DECKS_CONFIRMED = ("loading", "start")
POLLS = 60
# polls the Decks screen may still wait for its decks before the capture stops (nothing unpacks from there)
DECKS_STUCK_POLLS = 5


def seekers_lua(red, blue):
    return SEEKERS_LUA.replace("@RED@", red).replace("@BLUE@", blue)


def wait_setup_ready(ex_fn, sleep_fn, polls=POLLS):
    """Poll POLL_LUA until setup_ready; raise (never record a pair) when it does not come or the Decks screen keeps
    waiting for its decks."""
    st, stuck = "", 0
    for _ in range(polls):
        sleep_fn(2)
        st = str(ex_fn(POLL_LUA))
        if st.startswith("setup_ready|"):
            return st
        stuck = stuck + 1 if st.endswith("|choose") else 0
        if stuck >= DECKS_STUCK_POLLS:
            raise RuntimeError(f"still on the Decks screen ({st}): the decks were never confirmed (onConfirmDecks)")
    raise RuntimeError(f"setup_ready did not come after {polls} polls (last: {st})")


def check_pieces(red, blue, recs, keep):
    """Every kept seat must have tray pieces: an empty tray means the seat never unpacked, not a seeker without
    terrain (every box carries five)."""
    for seat in keep:
        if not any(r.get("seat") == seat for r in recs):
            seeker = red if seat == "player1" else blue
            raise RuntimeError(f"{red} vs {blue}: {seat} ({seeker}) has no terrain pieces in its tray")


PAIRS = [
    ("sigrith", "auric"),
    ("thundersteps", "ingor"),
    ("vorendal", "morrida"),
    ("polinore", "londriel"),
    ("griza", "liena"),
    # Nar'Tak stage 15: eleven seekers, so the new one pairs with one already captured (kept once, from its first pair)
    ("nartak", "auric"),
    # Mad Jonru stage 13: the twelfth, paired with Vorendal (its terrain stand-in, captured already)
    ("jonru", "vorendal"),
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


def plan(pairs, only=None):
    """The pairs to drive, and per pair the seats to keep: each wanted seeker once, from the first pair that holds it.

    `only` (a set of seeker keys, or None for every seeker) narrows both."""
    out, seen = [], set()
    for red, blue in pairs:
        keep = []
        for seat, key in (("player1", red), ("player2", blue)):
            if key not in seen and (only is None or key in only):
                seen.add(key)
                keep.append(seat)
        if keep:
            out.append((red, blue, tuple(keep)))
    return out


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--seekers", default="", help="comma-separated seeker keys to capture (default: every seeker)")
    ap.add_argument("--out", default=os.path.join(HERE, "cache", "terrain_fixture.json"))
    args = ap.parse_args(argv)
    only = {k.strip() for k in args.seekers.split(",") if k.strip()} or None
    jobs = plan(PAIRS, only)
    known = {k for pair in PAIRS for k in pair}
    missing = sorted((only or set()) - known)
    if missing:
        raise SystemExit(f"no pair holds {', '.join(missing)}: add it to PAIRS")
    allrec = []
    for red, blue, keep in jobs:
        print(ex(MODE_LUA))
        time.sleep(3)
        print(ex(seekers_lua(red, blue)))
        time.sleep(1)
        stage = ex(DECKS_LUA)
        print("decks", stage)
        if stage not in DECKS_CONFIRMED:
            raise SystemExit(f"{red} vs {blue}: the Decks screen did not confirm the decks (stage {stage!r})")
        try:
            wait_setup_ready(ex, time.sleep)
        except RuntimeError as e:
            raise SystemExit(f"{red} vs {blue}: {e}") from None
        time.sleep(4)  # let the smooth moves settle so probes hit the resting pieces
        raw = ex(DUMP)
        if raw.startswith("ERR"):
            raise SystemExit(f"{red} vs {blue}: the tray dump failed: {raw}")
        recs = [r for r in json.loads(raw) if r["seat"] in keep]
        try:
            check_pieces(red, blue, recs, keep)
        except RuntimeError as e:
            raise SystemExit(str(e)) from None
        for r in recs:
            r["seeker"] = red if r["seat"] == "player1" else blue
        print(red, blue, len(recs), "pieces kept")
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
    out = args.out
    os.makedirs(os.path.dirname(out), exist_ok=True)
    with open(out, "w", encoding="utf-8") as f:
        json.dump(allrec, f, indent=1)
    print("wrote", out, len(allrec))


if __name__ == "__main__":
    main()
