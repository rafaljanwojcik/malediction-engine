#!/usr/bin/env python3
"""One command for a Workshop release: build from this commit, load, audit, upload, verify.

Needs Tabletop Simulator 2.0 running on this computer with its command-line tool (~/.tts/tts.exe).

What it protects against (owner, 2026-12-15: "less finicky and more pinned to current version of the repo ...
foolproof ... its possible there are some artifacts from previous games"):

- the upload dialog stores the RUNNING table, so anything done on the table since loading goes into the item.
  Here the release save is loaded by this script and nothing else runs before the upload, and the uploaded file
  is compared with the built file afterwards;
- a build from uncommitted or unmerged code. The build refuses a dirty tree and a commit that is not on
  origin/main (override: --allow-unmerged), and stamps the commit into the Global script (ENGINE_BUILD), which
  the audit and the final check read back from the running game;
- an item that does not start. After the upload the item is loaded from the Workshop list and a Clash game against
  a bot is started through the mod's own menu chain (mode, Seekers, the Decks screen); any Lua error fails the run.

Stages (run all with no --stage, or one at a time):
  build    make_release.py twice (same bytes), stamp the commit, write <TTS>/Saves/Malediction_release_<sha>.json
  load     load that save in the game and wait until it is ready
  audit    read the running table: the stamp, a fresh engine, no units, object count, no Lua error
  upload   tts workshop update --id <item>   (ONLY with --yes-upload)
  verify   the installed item file against the built save; then load the item and start a game

Run: python scripts/workshop_release.py [--stage S] [--yes-upload] [--item ID] [--tts-dir DIR] [--pristine PATH]
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import pathlib
import subprocess
import sys
import time

SCRIPTS = pathlib.Path(__file__).resolve().parent
ROOT = SCRIPTS.parent
ITEM = "3850136294"
TTS = pathlib.Path.home() / ".tts" / "tts.exe"
DEFAULT_TTS_DIR = pathlib.Path.home() / "Documents" / "My Games" / "Tabletop Simulator"
PRISTINE_NAME = "3408533548.json.pristine.20261203"
STAGES = ("build", "load", "audit", "upload", "verify")

# The running table, read back as one JSON string. Nothing here changes the table.
AUDIT_LUA = r"""
local units = 0
for _ in pairs((State and State.units) or {}) do units = units + 1 end
local top, guids = 0, {}
for _, o in ipairs(getAllObjects()) do top = top + 1 guids[top] = o.getGUID() end
return JSON.encode({
    build = rawget(_G, "ENGINE_BUILD"),
    engine = (EngineMode and EngineMode.enabled) and true or false,
    phase = State and State.current_phase,
    round = State and State.round,
    units = units,
    pending = State and State.pending_decision and State.pending_decision.type,
    objects = top,
    guids = guids,
    harness = rawget(_G, "TestHarness") ~= nil,
})
"""

# The mod's own startup chain (CLAUDE.md "Step 0"), one call per step. Confirm Seekers opens the Decks screen
# (lua/decks_ui.lua): nothing unpacks until its decks are confirmed. spec/s354_driver_sequences_spec.lua reads the
# SMOKE_* strings and the SMOKE_STEPS order out of this file and runs them against the engine: keep every Lua string
# in single quotes (one literal, or several inside parentheses) and every step as ("label", NAME, pause).
SMOKE_MODE_LUA = 'setupVsBotEasy(Player.getPlayers()[1]) return "ok"'
SMOKE_SEEKERS_LUA = 'onSeekerRed_sigrith() onSeekerBlue_auric() onConfirmSeekers() return "ok"'
# both seats to Easy bots: the game then plays itself, through setup, deploy and a whole round
SMOKE_BOTS_LUA = 'Bot.set_seat("player1", true) Bot.set_level("player1", "easy") return "ok"'
# the Decks screen, both box decks. A seat change may already have confirmed them (no human half left), so the
# confirm runs only while the screen still waits; the step answers the screen's stage
SMOKE_DECKS_LUA = (
    'if DecksUI and DecksUI.stage == "choose" then onConfirmDecks() end '
    'return tostring(rawget(_G, "DecksUI") and DecksUI.stage)'
)
SMOKE_STEPS = (
    ("mode", SMOKE_MODE_LUA, 12),
    ("seekers", SMOKE_SEEKERS_LUA, 6),
    ("bots", SMOKE_BOTS_LUA, 2),
    ("decks", SMOKE_DECKS_LUA, 2),
)
# What the "decks" step must answer: the decks are confirmed (unpacking) or already at Start.
DECKS_CONFIRMED = ("loading", "start")
# pending | phase | round | Decks screen stage
SMOKE_STATE = (
    'return tostring(State.pending_decision and State.pending_decision.type) .. "|" .. '
    'tostring(State.current_phase) .. "|" .. tostring(State.round) .. "|" .. '
    'tostring(rawget(_G, "DecksUI") and DecksUI.stage)'
)
SMOKE_POLLS = 80  # about ten minutes at most; a round of two Easy bots takes four to six
SMOKE_PAUSE = 8
# Polls the Decks screen may still wait for its decks before the run fails (about a minute): nothing unpacks
# until they are confirmed, so the game can never reach round 2 from there.
DECKS_STUCK_POLLS = 8


class Fail(Exception):
    pass


def sh(cmd: list[str], cwd: pathlib.Path | None = None, check: bool = True) -> str:
    r = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, encoding="utf-8", errors="replace")
    if check and r.returncode != 0:
        raise Fail(f"{' '.join(cmd[:4])} ... exit {r.returncode}\n{(r.stdout + r.stderr)[-1500:]}")
    return r.stdout


def tts(*args: str, stdin: str | None = None, timeout: int = 60) -> dict:
    cmd = [str(TTS), "--json", "--timeout", str(timeout), *args]
    r = subprocess.run(cmd, input=stdin, capture_output=True, text=True, encoding="utf-8", errors="replace")
    try:
        return json.loads(r.stdout)
    except json.JSONDecodeError as e:
        raise Fail(f"tts {' '.join(args[:3])}: no JSON answer\n{(r.stdout + r.stderr)[-800:]}") from e


def lua(code: str, timeout: int = 60):
    end = time.time() + 180
    while True:
        d = tts("lua", "run", "--stdin", stdin=code, timeout=timeout)
        err = d.get("error")
        # `status` can read ready a moment before a new table starts to load: wait a loading table out here
        if err and isinstance(err, dict) and err.get("code") == "not_ready" and time.time() < end:
            time.sleep(5)
            continue
        break
    if d.get("error"):
        raise Fail(f"lua run: {d['error']}")
    return (d.get("result") or {}).get("value")


def lua_errors() -> list[str]:
    d = tts("events", "--types", "lua.error")
    out = []
    for e in ((d.get("result") or {}).get("events")) or []:
        out.append(str((e.get("data") or e).get("message", e))[:200])
    return out


def wait_ready(seconds: int = 240) -> None:
    end = time.time() + seconds
    while time.time() < end:
        d = tts("status")
        r = d.get("result") or d
        if r.get("ready") is True or r.get("phase") == "ready":
            time.sleep(8)  # the engine's own part lands a few seconds after the table
            return
        time.sleep(4)
    raise Fail("the table did not become ready")


def git(*args: str) -> str:
    return sh(["git", "-C", str(ROOT), *args]).strip()


def sha256(p: pathlib.Path) -> str:
    return hashlib.sha256(p.read_bytes()).hexdigest()


def stage_build(a) -> pathlib.Path:
    dirty = git("status", "--porcelain", "--untracked-files=no")
    if dirty and not a.allow_dirty:
        raise Fail("uncommitted changes in the tree:\n" + dirty[:600])
    head = git("rev-parse", "HEAD")
    if not a.allow_unmerged:
        git("fetch", "-q", "origin", "main")
        on_main = subprocess.run(["git", "-C", str(ROOT), "merge-base", "--is-ancestor", head, "origin/main"])
        if on_main.returncode != 0:
            raise Fail(f"{head[:9]} is not on origin/main (merge first, or pass --allow-unmerged)")
    short = head[:9]
    pristine = a.pristine or (a.tts_dir / "Mods" / "Workshop" / PRISTINE_NAME)
    if not pristine.exists():
        raise Fail(f"no pristine official mod at {pristine}")
    out = a.tts_dir / "Saves" / f"Malediction_release_{short}.json"
    twin = out.with_suffix(".twin.json")
    for target in (out, twin):
        sh(
            [sys.executable, str(SCRIPTS / "make_release.py"), "--pristine", str(pristine), "--out", str(target)],
            cwd=ROOT,
        )
    same = sha256(out) == sha256(twin)
    twin.unlink()
    if not same:
        raise Fail("two builds of the same commit differ")
    data = json.loads(out.read_text(encoding="utf-8"))
    stamp = f'ENGINE_BUILD = "{short}"\n'
    if not data["LuaScript"].startswith("ENGINE_BUILD = "):
        data["LuaScript"] = stamp + data["LuaScript"]
    out.write_text(json.dumps(data, indent=2, ensure_ascii=False), encoding="utf-8", newline="\n")
    print(
        f"build   {out.name}  commit {short}  objects {len(data['ObjectStates'])}  script {len(data['LuaScript'])} chars"
    )
    return out


def built_save(a) -> pathlib.Path:
    short = git("rev-parse", "HEAD")[:9]
    p = a.tts_dir / "Saves" / f"Malediction_release_{short}.json"
    if not p.exists():
        raise Fail(f"{p.name} is not built yet (run --stage build)")
    return p


def stage_load(a) -> None:
    p = built_save(a)
    d = tts("saves", "load", p.name, timeout=120)
    if d.get("error"):
        raise Fail(f"saves load: {d['error']}")
    time.sleep(10)
    wait_ready()
    print(f"load    {p.name} is on the table")


def stage_audit(a) -> dict:
    p = built_save(a)
    data = json.loads(p.read_text(encoding="utf-8"))
    short = git("rev-parse", "HEAD")[:9]
    got = json.loads(lua(AUDIT_LUA))
    problems = []
    if got.get("build") != short:
        problems.append(f"the running table is build {got.get('build')!r}, not {short}")
    if got.get("harness"):
        problems.append("the dev test harness is in this build")
    if got.get("units"):
        problems.append(f"{got['units']} units are in the engine state: a game was started on this table")
    if not got.get("engine"):
        problems.append("the rules engine is off on this table (the release ships it on)")
    if got.get("round") not in (None, 0, 1) or got.get("pending") not in (None, "nil"):
        problems.append(f"the engine is not fresh: round {got.get('round')}, prompt {got.get('pending')}")
    want = _guids(data, live=True)
    known = set(want)
    seen = sorted(g if g in known else "aura" for g in (got.pop("guids", None) or []))
    if seen != want:
        extra = [g for g in seen if g not in known][:8]
        problems.append(
            f"objects differ from the built save: {len(seen)} on the table, {len(want)} expected; "
            f"missing {sorted(set(want) - set(seen))[:8]}, unknown {extra}"
        )
    errs = lua_errors()
    if errs:
        problems.append(f"{len(errs)} Lua errors since the game started: {errs[0]}")
    print(f"audit   {json.dumps(got)}")
    if problems:
        raise Fail("audit:\n  " + "\n  ".join(problems))
    return got


def stage_upload(a) -> None:
    if not a.yes_upload:
        raise Fail("the upload needs --yes-upload (the owner's yes for this release)")
    stage_audit(a)  # nothing may have happened on the table since the load
    before = tts("workshop", "status").get("result") or {}
    if before.get("busy"):
        raise Fail("an upload is already running")
    d = tts("workshop", "update", "--id", a.item, timeout=600)
    print(f"upload  state {d.get('state')}  error {d.get('error')}")
    end = time.time() + 600
    while time.time() < end:
        st = tts("workshop", "status").get("result") or {}
        if not st.get("busy"):
            if st.get("error"):
                raise Fail(f"upload: {st['error']}")
            print(f"upload  done: {json.dumps(st)}")
            return
        time.sleep(5)
    raise Fail("the upload did not finish in 10 minutes; read `tts workshop status` before any retry")


def _is_aura(o: dict) -> bool:
    """The official mod's aura objects destroy and re-make themselves on load: a new GUID every time, and the
    re-made one is saved without its script (its parent sets it at run time). In the built save they are told by
    their script, in a file the game wrote by their place: off the table at x = -151, no script, no name."""
    script = o.get("LuaScript") or ""
    if "self.destruct()" in script and "parent ~= nil" in script:
        return True
    t = o.get("Transform") or {}
    return o.get("Name") == "Custom_Model" and not script and not o.get("Nickname") and abs(t.get("posX", 0) + 151) < 1


def _guids(data: dict, live: bool = False) -> list[str]:
    """Sorted object identities of a save: the GUID, "aura" for an aura object. `live` drops what
    getAllObjects() does not list (hand zones)."""
    out = []
    for o in data["ObjectStates"]:
        if live and o.get("Name") == "HandTrigger":
            continue
        out.append("aura" if _is_aura(o) else o.get("GUID", ""))
    return sorted(out)


def stage_verify(a) -> None:
    p = built_save(a)
    built = json.loads(p.read_text(encoding="utf-8"))
    item = a.tts_dir / "Mods" / "Workshop" / f"{a.item}.json"
    if not item.exists():
        raise Fail(f"no installed item file at {item}")
    # The game rewrites the installed file a few seconds after the upload reports success. A file older than
    # the built save is the previous release: wait for the new one (seen 2026-12-16, a false "script differs").
    waited = 0
    while item.stat().st_mtime < p.stat().st_mtime and waited < 180:
        time.sleep(5)
        waited += 5
    if item.stat().st_mtime < p.stat().st_mtime:
        raise Fail(f"the installed item file is older than the build ({item.name}); the upload has not arrived")
    up = json.loads(item.read_text(encoding="utf-8"))
    age_min = (time.time() - item.stat().st_mtime) / 60
    problems = []
    norm = lambda s: (s or "").replace("\r\n", "\n")  # noqa: E731
    if norm(up.get("LuaScript")) != norm(built["LuaScript"]):
        problems.append("the item's Global script differs from the built one")
    if norm(up.get("XmlUI")) != norm(built.get("XmlUI")):
        problems.append("the item's XmlUI differs from the built one")
    if _guids(up) != _guids(built):
        extra = sorted(set(_guids(up)) - set(_guids(built)))[:8]
        gone = sorted(set(_guids(built)) - set(_guids(up)))[:8]
        problems.append(f"objects differ: extra {extra}, missing {gone}")
    squash = lambda t: "".join((t or "").split())  # noqa: E731  (the game re-writes line ends and trailing blanks)
    mine = {o.get("GUID"): o for o in built["ObjectStates"] if not _is_aura(o)}
    for o in up["ObjectStates"]:
        b = mine.get(o.get("GUID"))
        if b is None:
            continue
        if squash(o.get("LuaScript")) != squash(b.get("LuaScript")):
            problems.append(f"object {o.get('GUID')} ({o.get('Name')}): its script differs from the built save")
        if len(o.get("ContainedObjects") or []) != len(b.get("ContainedObjects") or []):
            problems.append(f"object {o.get('GUID')} ({o.get('Name')}): it holds a different number of objects")
        t, u = o.get("Transform") or {}, b.get("Transform") or {}
        if max(abs(t.get(k, 0) - u.get(k, 0)) for k in ("posX", "posY", "posZ")) > 0.5:
            problems.append(f"object {o.get('GUID')} ({o.get('Name')}): it is not where the built save has it")
    if norm(up.get("LuaScriptState")) != norm(built.get("LuaScriptState")):
        print(
            f"verify  note: the saved script state differs ({len(up.get('LuaScriptState') or '')} chars against "
            f"{len(built.get('LuaScriptState') or '')}); the game writes it on save"
        )
    print(f"verify  item file {item.name}: written {age_min:.0f} min ago, {len(up['ObjectStates'])} objects")
    if problems:
        raise Fail("verify:\n  " + "\n  ".join(problems))
    listed = tts("workshop", "list").get("result") or {}
    files = [f for f in (listed.get("games") or []) if f.get("workshopId") == a.item]
    if not files:
        raise Fail("the item is not in the game's Workshop list")
    name = files[0]["file"]
    d = tts("workshop", "load", str(name), timeout=120)
    if d.get("error"):
        raise Fail(f"workshop load: {d['error']}")
    time.sleep(10)
    wait_ready()
    got = json.loads(lua(AUDIT_LUA))
    short = git("rev-parse", "HEAD")[:9]
    if got.get("build") != short:
        raise Fail(f"the item loaded from the Workshop list is build {got.get('build')!r}, not {short}")
    run_smoke_steps(lua, time.sleep)
    state = poll_smoke(lua, time.sleep)
    errs = lua_errors()
    pending = ((tts("network", "permissions").get("result") or {}).get("pending")) or []
    print(f"verify  bot game from the Workshop item reached: {state}; Lua errors {len(errs)}; prompts {len(pending)}")
    if errs:
        raise Fail(f"Lua errors in the game from the item: {errs[0]}")
    if pending:
        raise Fail(f"the game is waiting for a network permission: {pending[0]}")
    if not reached_round_2(state):
        raise Fail(f"the bot game from the item did not reach round 2: {state}")


def parse_smoke_state(text) -> dict:
    """SMOKE_STATE's answer 'pending|phase|round|decks' as a dict (missing fields read 'nil')."""
    parts = (str(text).split("|") + ["nil"] * 4)[:4]
    return dict(zip(("pending", "phase", "round", "decks"), parts, strict=True))


def reached_round_2(text) -> bool:
    r = parse_smoke_state(text)["round"]
    return r.isdigit() and int(r) >= 2


def run_smoke_steps(lua_fn, sleep_fn) -> None:
    """Run SMOKE_STEPS in order. The "decks" step must leave the Decks screen confirmed: a screen still waiting for
    a Ready never unpacks, and the poll would only time out ten minutes later."""
    for label, code, pause in SMOKE_STEPS:
        got = lua_fn(code)
        if label == "decks" and str(got) not in DECKS_CONFIRMED:
            raise Fail(
                f"the Decks screen did not confirm the decks (its stage reads {got!r}, not loading or start): "
                "onConfirmDecks() is missing from this build, or a half is still waiting for its Ready"
            )
        sleep_fn(pause)


def poll_smoke(lua_fn, sleep_fn, polls: int = SMOKE_POLLS) -> str:
    """Poll SMOKE_STATE until round 2; fail at once when the Decks screen keeps waiting for its decks."""
    state, stuck = "", 0
    for _ in range(polls):
        state = str(lua_fn(SMOKE_STATE))
        if reached_round_2(state):
            return state
        stuck = stuck + 1 if parse_smoke_state(state)["decks"] == "choose" else 0
        if stuck >= DECKS_STUCK_POLLS:
            raise Fail(
                f"the game is still on the Decks screen after {stuck} polls ({state}): nobody confirmed the decks, "
                "so nothing was unpacked (the smoke steps need onConfirmDecks())"
            )
        sleep_fn(SMOKE_PAUSE)
    return state


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--stage", choices=STAGES)
    ap.add_argument("--item", default=ITEM)
    ap.add_argument("--tts-dir", type=pathlib.Path, default=DEFAULT_TTS_DIR)
    ap.add_argument("--pristine", type=pathlib.Path)
    ap.add_argument("--yes-upload", action="store_true", help="the owner's yes for this release")
    ap.add_argument("--allow-dirty", action="store_true")
    ap.add_argument("--allow-unmerged", action="store_true")
    a = ap.parse_args(argv)
    if not TTS.exists():
        print(f"no command-line tool at {TTS} (Tabletop Simulator 2.0)", file=sys.stderr)
        return 2
    os.environ.setdefault("PYTHONUTF8", "1")
    run = {
        "build": stage_build,
        "load": stage_load,
        "audit": stage_audit,
        "upload": stage_upload,
        "verify": stage_verify,
    }
    try:
        for s in [a.stage] if a.stage else STAGES:
            if s == "upload" and not a.stage and not a.yes_upload:
                print("upload  skipped (no --yes-upload): build, load and audit passed; nothing was uploaded")
                return 0
            run[s](a)
    except Fail as e:
        print(f"FAILED  {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
