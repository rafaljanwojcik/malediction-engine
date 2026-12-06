"""Headless bot-vs-bot match harness (Stage 3 M4, S87): measure win rates.

Runs N whole Clash games between two bot levels with NO Tabletop Simulator:
each game is scripts/bot_match/game.lua under spec/tts_mock.lua, with both
seats on the bot roster. Games are played in SEAT-SWAPPED PAIRS: game 2k has A
at Red (player1), game 2k+1 the same seed with A at Blue, each side keeping its
own seeker. That cancels a SEAT edge out of A's win rate; it does NOT cancel a
seeker edge (A keeps its seeker across the pair), which is why seekers are drawn
at random per pair and reported per pairing.

Output: scripts/cache/bot_match/<UTC stamp>_<a>_vs_<b>/
    games.jsonl     one JSON line per game (the worker's result + pairing)
    stuck/<n>.json  every stuck / error / timeout game in full
    summary.json    the table below, machine-readable
and a printed table: A wins, B wins, capped, stuck, error, timeout; A's win
rate over DECIDED games with a Wilson 95% CI and a two-sided binomial p vs
0.5; the 70% acceptance bar (met iff the Wilson LOWER bound >= 0.70); a pair
tally; mean/median rounds; CPU per game; terrain and level-canary checks;
split by A's seat and by seeker pair.

Level gates (a != b only). No verdict is printed, and the exit code is non-zero,
when any game did not apply both levels (Bot.set_level / Bot.level read back at
start AND end), or when the level canary Bot._level_hits shows the non-normal
side branching on its level in fewer than 90% of games ("LEVEL NOT EXERCISED").

Fidelity (read before trusting a number): terrain from a live capture (on by
default, --no-terrain to disable), virtual dice, logical units with their box
standee's base size, every Wait collapses to zero width, decks seeded from the
shipped seeker boxes, Phases.start_game called directly (ruling M4-ctl-3), and
games are NOT replayable (Lua string-hash order). See scripts/bot_match/game.lua.

Usage:
    python scripts/bot_match.py --a normal --b normal --games 40
    python scripts/bot_match.py --a hard --b normal --games 200 --workers 4
    python scripts/bot_match.py --selftest
    python scripts/bot_match.py --a punisher --b hard --games 20 --workers 2

S192: --a-flags / --b-flags key=value,... set Bot.seat_flags for that side's seat (they follow the side across
the seat swap); with --a == --b the flags (and --a-off / --b-off) are the A/B identity, e.g.
    python scripts/bot_match.py --a hard --b hard --a-flags setup_v2=1 --b-flags setup_v2=0 --games 40
An equal-level A/B run's bar is A winning >= 50% of its decided games (AB_BAR, the point estimate). When either side
names setup_v2, the setup-v2 canary must show v2 ran for the side meant to play it and never for the other, in every
game with a setup probe, or there is no verdict (exit 3). setup_v2 takes only a switch word (1/0, true/false, ...).
Every game's row carries "setup" (SETUP_SCHEMA below; scripts/bot_match/setup_probe.lua), summarised per side
in summary.json "setup"; scripts/bot_match/setup_dossier.py draws the boards for the setup judge
(docs/dev/setup_judge_rubric.md).

S104: --a / --b also take "punisher", the scripted group-wait-punish seat
(scripts/bot_match/punisher.lua) on a Normal bot seat; and every game's result
carries per-seat positional counters (lone commits, fed units, short moves ...,
defined in game.lua install_probe), printed as means per game, A vs B, and
written to summary.json under "counters".
"""

from __future__ import annotations

import argparse
import json
import math
import os
import random
import re
import shutil
import statistics
import subprocess
import sys
import tempfile
import time
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor, as_completed
from datetime import UTC, datetime
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
WORKER = ROOT / "scripts" / "bot_match" / "game.lua"
DECKS = ROOT / "scripts" / "bot_match" / "seeker_decks.lua"
CACHE = ROOT / "scripts" / "cache" / "bot_match"
LEVELS = ("easy", "normal", "hard", "punisher")
# S104: "punisher" is a scripted seat (scripts/bot_match/punisher.lua) on top of
# a NORMAL bot seat; the level gates read it as normal.
BOT_LEVEL = {"punisher": "normal"}
# S104: the per-seat positional counters (game.lua install_probe defines each),
# summarised as a mean per game per side.
COUNTER_KEYS = (
    "lone_commits",
    "lone_commits_strict",
    "carrier_lone",
    "seeker_lone",
    "units_lost",
    "carriers_lost",
    "seekers_lost",
    "fed",
    "kills_on_lone",
    "first_blood_round",
    "charges",
    "ranged_charges",
    "ranged_shots",
    "shots_from_contact",
    "activations",
    "act_strikes",
    "act_away",
    "idle_activations",
    "moves",
    "short_moves",
    "wasted_reach",
    "backtrack",
    "still_rounds",
    "still_rounds_free",
    "reinforcements",
    "home_deploys",
    "stationary_home",
    "bids_made",
    "bids_passed",
    "bid_cost",
    "spells_action",
    "echo_unspent_end",
    "claims",
    "claims_r1",
    "claims_r2",
    "claims_r3",
)
BAR = 0.70
# S192: an equal-level A/B run (sides differing by --*-off / --*-flags): A's decided-game win rate >= 50%.
AB_BAR = 0.50
CANARY_SHARE = 0.90
# The one red line known to be benign: the engine refusing a bot's second
# ranged attack under Reload (a bot enumeration gap; the watchdog moves on).
BENIGN_RED = ("Attack failed: Reload: only one ranged attack per activation",)
# S92 (RP-10): attention sources the FAKE world raises by construction -- it has
# no cards on the table at all (no relic display GUIDs, no relic card GUIDs, no
# docked attachment cards), so every display claim, every relic carrier's defeat
# and every defeated unit's kit says "move it by hand". Counted, but reported
# apart from the rest.
HEADLESS_ATTENTION = ("Relic claim", "Relic return", "Defeat", "Necrophage")
# S92 (M5 stage 3b): the bot now answers Necrophage and Call the Fallen, whose
# physical mirrors need a discard / deck OBJECT the fake world never has
# ("Necrophage": the banish finds no card; Call the Fallen: "no deck object").
# Headless-only, so they sit with the fake world's other no-card lines.
HEADLESS_RED = ("[Call the Fallen] physical mirror failed to move",)
# S92 (fix round, M5-ctl-8): the dock-discard retries (Caldera's Fist,
# Everlasting Heart, Deadly Bargain) now read a false return; the fake world
# docks no attachment CARDS, so every such discard misses headless; Consume
# Carcass's banish move finds no discard-pile object headless either.
HEADLESS_ATTENTION = HEADLESS_ATTENTION + ("Caldera's Fist", "Everlasting Heart", "Deadly Bargain", "Consume Carcass")
HEADLESS_RED_DOCK = (
    "was destroyed, but its card could not be moved to",
    "to the banish pile on the table",
)


def real_attention(r: dict) -> int:
    by = r.get("attention_by_source") or {}
    return sum(n for src, n in by.items() if src not in HEADLESS_ATTENTION)


# ---------------------------------------------------------------------------
# The Lua interpreter: the same one busted runs on (lua / lua5.x on PATH).
# ---------------------------------------------------------------------------


def find_lua() -> str:
    """The first of lua, lua5.4, lua5.3, lua5.2, lua5.1 on PATH (busted's own)."""
    env = os.environ.get("BOT_MATCH_LUA")
    if env:
        return env
    for name in ("lua", "lua5.4", "lua5.3", "lua5.2", "lua5.1"):
        hit = shutil.which(name)
        if hit:
            return hit
    raise SystemExit("no Lua interpreter on PATH (tried lua, lua5.4 .. lua5.1); set BOT_MATCH_LUA")


def lua_version(lua: str) -> str:
    out = subprocess.run([lua, "-v"], capture_output=True, text=True, encoding="utf-8", errors="replace", check=False)
    return (out.stdout or out.stderr).strip()


def seeker_keys() -> list[str]:
    keys = []
    with open(DECKS, encoding="utf-8") as f:
        for line in f:
            s = line.strip()
            if line.startswith("    ") and not line.startswith("        ") and s.endswith("= {"):
                keys.append(s.split()[0])
    return keys


# ---------------------------------------------------------------------------
# Statistics (stdlib only).
# ---------------------------------------------------------------------------


def wilson(k: int, n: int, z: float = 1.959964) -> tuple[float, float]:
    if n == 0:
        return (0.0, 1.0)
    p = k / n
    den = 1 + z * z / n
    centre = (p + z * z / (2 * n)) / den
    half = z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n)) / den
    return (max(0.0, centre - half), min(1.0, centre + half))


def binom_p_two_sided(k: int, n: int) -> float:
    """Exact two-sided binomial test vs p = 0.5."""
    if n == 0:
        return 1.0
    pmf = [math.comb(n, i) / 2**n for i in range(n + 1)]
    obs = pmf[k]
    return min(1.0, sum(p for p in pmf if p <= obs * (1 + 1e-9)))


# ---------------------------------------------------------------------------
# Jobs and workers.
# ---------------------------------------------------------------------------


def seat_level(args, side: str) -> str:
    """The worker's level word for a side: the level, plus "-key,key" when --a-off / --b-off names tuning
    keys that side plays WITHOUT (S100: Bot.TUNE_OFF, so one run can set new play against old)."""
    level = getattr(args, side)
    off = getattr(args, f"{side}_off", "") or ""
    return f"{level}-{off}" if off else level


FLAG_KEY = re.compile(r"^[A-Za-z_]\w*$")
FLAG_VALUE = re.compile(r"^[\w.+-]+$")
FLAG_TRUE = ("1", "true", "on", "yes", "y")
FLAG_FALSE = ("0", "false", "off", "no", "n", "none")
# Flags the bot reads as a switch: any value but a true / false word is refused (the bot turns setup_v2 ON for
# any string it does not know as false, so "setup_v2=nope" would silently run v2).
BOOL_FLAGS = ("setup_v2",)


def parse_flags(s: str | None) -> dict:
    """S192: --a-flags / --b-flags, "key=value,key=value" -> {key: value}, values as the worker reads them:
    1/true/on/yes/y -> True, 0/false/off/no/n/none -> False, a number -> the number, else the string
    (game.lua Game.parse_flags). A BOOL_FLAGS key takes only a true / false word.
    """
    out: dict = {}
    for item in (s or "").split(","):
        item = item.strip()
        if not item:
            continue
        k, sep, v = item.partition("=")
        k, v = k.strip(), v.strip()
        if not sep or not FLAG_KEY.match(k) or not FLAG_VALUE.match(v):
            raise SystemExit(f"bad seat flag {item!r}: want key=value (letters, digits, _ . + -)")
        low = v.lower()
        if k in BOOL_FLAGS and low not in FLAG_TRUE + FLAG_FALSE:
            raise SystemExit(f"bad seat flag {item!r}: {k} is a switch, want one of {'/'.join(FLAG_TRUE + FLAG_FALSE)}")
        if low in FLAG_TRUE:
            out[k] = True
        elif low in FLAG_FALSE:
            out[k] = False
        else:
            try:
                out[k] = int(v)
            except ValueError:
                try:
                    out[k] = float(v)
                except ValueError:
                    out[k] = v
    return out


def flags_arg(flags: dict) -> str:
    """{key: value} -> the worker's "key=value,..." (sorted; booleans as 1 / 0)."""
    parts = []
    for k in sorted(flags):
        v = flags[k]
        parts.append(f"{k}={int(v) if isinstance(v, bool) else v}")
    return ",".join(parts)


def side_flags(args, side: str) -> dict:
    return parse_flags(getattr(args, f"{side}_flags", "") or "")


def side_label(args, side: str) -> str:
    """A side's identity: its level, the tuning keys it plays without, its seat flags."""
    level = getattr(args, side)
    off = getattr(args, f"{side}_off", "") or ""
    fl = flags_arg(side_flags(args, side))
    return level + (f" -{off}" if off else "") + (f" [{fl}]" if fl else "")


def identities_differ(args) -> bool:
    """Equal levels can still be an A/B run: the sides differ by their --*-off keys or their --*-flags."""
    return (getattr(args, "a_off", "") or "") != (getattr(args, "b_off", "") or "") or side_flags(
        args, "a"
    ) != side_flags(args, "b")


def run_side_name(args, side: str) -> str:
    """A side's part of the run directory name: the level, plus its flags as key-value (no '=' or ',')."""
    fl = side_flags(args, side)
    tail = "".join(f"+{k}-{int(v) if isinstance(v, bool) else v}" for k, v in sorted(fl.items()))
    return getattr(args, side) + tail


def plan_jobs(args, keys: list[str]) -> list[dict]:
    """Seat-swapped pairs. --games is rounded UP to an even number."""
    rng = random.Random(args.seed)
    pool = args.seekers.split(",") if args.seekers else keys
    # S96 (M7): --a-seekers limits only side A's draw; B still draws from
    # `pool`. Unset, A draws from `pool` exactly as before (same RNG calls).
    a_seekers = getattr(args, "a_seekers", "") or ""
    a_pool = a_seekers.split(",") if a_seekers else pool
    for k in list(pool) + list(a_pool):
        if k not in keys:
            raise SystemExit(f"unknown seeker {k!r}; known: {', '.join(keys)}")
    jobs = []
    pairs = (args.games + 1) // 2
    for i in range(pairs):
        game_seed = rng.randrange(1, 2**31 - 1)
        sa, sb = rng.choice(a_pool), rng.choice(pool)
        jobs.append(
            dict(
                n=2 * i,
                pair=i,
                seed=game_seed,
                a_seat="player1",
                p1=f"{sa}:{seat_level(args, 'a')}",
                p2=f"{sb}:{seat_level(args, 'b')}",
                a_seeker=sa,
                b_seeker=sb,
            )
        )
        jobs.append(
            dict(
                n=2 * i + 1,
                pair=i,
                seed=game_seed,
                a_seat="player2",
                p1=f"{sb}:{seat_level(args, 'b')}",
                p2=f"{sa}:{seat_level(args, 'a')}",
                a_seeker=sa,
                b_seeker=sb,
            )
        )
    return jobs


def run_batch(lua: str, batch: list[dict], args, tmpdir: Path) -> list[dict]:
    """One worker process plays a batch of games, one JSON line each."""
    listing = tmpdir / f"batch_{batch[0]['n']}.txt"
    with open(listing, "w", encoding="utf-8") as f:
        for j in batch:
            f.write(f"{j['n']} {j['seed']} {j['p1']} {j['p2']} {j['a_seat']}\n")
    cmd = [
        lua,
        str(WORKER),
        f"games={listing}",
        f"max_rounds={args.max_rounds}",
        f"deadline={args.timeout}",
        f"terrain={0 if args.no_terrain else 1}",
    ]
    # Learned policy stage 0: each game's decision record to <out>/decisions/game_<n>.jsonl.
    record_dir = getattr(args, "record_dir", None)
    if record_dir:
        cmd += [
            f"record={record_dir}",
            f"run={getattr(args, 'run_name', '')}",
            f"explore={args.explore}",
            f"explore_mode={getattr(args, 'explore_mode', 'grouped')}",
        ]
    if getattr(args, "deterministic", False):
        cmd.append("det=1")
    # S192: per-side seat flags; the worker maps side -> seat by each job's a_seat (Bot.seat_flags).
    flags = {side: side_flags(args, side) for side in ("a", "b")}
    for side, fl in flags.items():
        if fl:
            cmd.append(f"flags_{side}={flags_arg(fl)}")
    # Learned policy stage 1: side A / B played by a model.lua (game.lua policy_a / policy_b).
    for side in ("a", "b"):
        pol = getattr(args, f"{side}_policy", None)
        if pol:
            cmd.append(f"policy_{side}={Path(pol).resolve()}")
    if getattr(args, "policy_margin", None) is not None:
        cmd.append(f"policy_margin={args.policy_margin}")
    if getattr(args, "policy_mode", None):
        cmd.append(f"policy_mode={args.policy_mode}")
    if getattr(args, "policy_kind_allow", None):
        cmd.append(f"policy_kind_allow={args.policy_kind_allow.replace(' ', '')}")
    # the look-ahead seat (branch.lua + value.lua) and the table-held dice
    for side in ("a", "b"):
        la = getattr(args, f"{side}_lookahead", None)
        if la:
            cmd.append(f"lookahead_{side}={Path(la).resolve()}")
    for flag in ("la_k", "la_n", "la_leak", "la_depth", "la_m"):
        v = getattr(args, flag, None)
        if v is not None:
            cmd.append(f"{flag}={v}")
    if getattr(args, "la_debug", False):
        cmd.append("la_debug=1")
    if getattr(args, "la_true_dice", False):
        cmd.append("la_true_dice=1")
    if getattr(args, "rng", None) == "lua":
        cmd.append("rng=lua")
    # the intent seat (scripts/bot_match/intent.lua): a model dir per side, its mode, allow list, min p
    for side in ("a", "b"):
        it = getattr(args, f"{side}_intent", None)
        if it:
            cmd.append(f"intent_{side}={Path(it).resolve()}")
    if getattr(args, "intent_mode", None):
        cmd.append(f"intent_mode={args.intent_mode}")
    if getattr(args, "intent_allow", None):
        cmd.append(f"intent_allow={args.intent_allow.replace(' ', '')}")
    if getattr(args, "intent_min_p", None) is not None:
        cmd.append(f"intent_min_p={args.intent_min_p}")
    if getattr(args, "intent_debug", False):
        cmd.append("intent_debug=1")
    # S152: the remote / scripted seats (game.lua install_remote / install_scripted).
    for side in ("a", "b"):
        if getattr(args, f"{side}_remote", False):
            cmd.append(f"remote_{side}=bot_first")
        if getattr(args, f"{side}_scripted", False):
            cmd.append(f"scripted_{side}=1")
    # Wall-clock backstop well past the in-Lua CPU deadline, per game.
    wall = (args.timeout + 30) * len(batch) + 30
    by_n = {j["n"]: j for j in batch}
    results: dict[int, dict] = {}
    try:
        proc = subprocess.run(
            cmd, cwd=ROOT, capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=wall, check=False
        )
        out, err = proc.stdout, proc.stderr
    except subprocess.TimeoutExpired as e:
        raw = e.stdout or b""
        out = raw.decode("utf-8", errors="replace") if isinstance(raw, bytes) else raw
        err = "worker wall-clock timeout"
    for line in out.splitlines():
        line = line.strip()
        if not line.startswith("{"):
            continue
        try:
            r = json.loads(line)
        except json.JSONDecodeError:
            continue
        n = int(r.get("id", -1))
        if n in by_n:
            results[n] = r
    out_list = []
    for j in batch:
        r = results.get(j["n"])
        if r is None:
            r = {"outcome": "error", "reason": f"worker died: {(err or '').strip()[-400:]}", "ticks": 0, "cpu_s": 0}
        r.update({k: j[k] for k in ("n", "pair", "seed", "a_seat", "a_seeker", "b_seeker")})
        r["a_flags"], r["b_flags"] = flags["a"], flags["b"]
        # an empty Lua table arrives as []: the per-seat flags as the worker applied them, always a dict
        sf = r.get("seat_flags")
        if isinstance(sf, dict):
            r["seat_flags"] = {pk: (v if isinstance(v, dict) else {}) for pk, v in sf.items()}
        w = r.get("winner") if r.get("outcome") == "win" else None
        r["a_won"] = None if w is None else (w == j["a_seat"])
        out_list.append(r)
    return out_list


def run_jobs(lua: str, jobs: list[dict], args, progress=True) -> list[dict]:
    batch_size = max(1, args.batch)
    batches = [jobs[i : i + batch_size] for i in range(0, len(jobs), batch_size)]
    results = []
    with tempfile.TemporaryDirectory(prefix="bot_match_") as td:
        tmp = Path(td)
        with ThreadPoolExecutor(max_workers=max(1, args.workers)) as ex:
            futs = [ex.submit(run_batch, lua, b, args, tmp) for b in batches]
            for f in as_completed(futs):
                got = f.result()
                results.extend(got)
                if progress:
                    print(f"  {len(results)}/{len(jobs)} games", flush=True)
    results.sort(key=lambda r: r["n"])
    return results


# ---------------------------------------------------------------------------
# Summary.
# ---------------------------------------------------------------------------


def non_benign_red(r: dict) -> list[str]:
    return [s for s in r.get("red_lines") or [] if not (any(b in s for b in BENIGN_RED) or _headless_red(s))]


def _headless_red(s: str) -> bool:
    # The dock-discard / banish misses (M5-ctl-8: the fake world has no dock or
    # pile cards), and only the Call the Fallen mirror's "no deck object" line
    # (no deck object); Convoke's deck search and every other line stay red.
    if any(h in s for h in HEADLESS_RED_DOCK):
        return True
    return any(h in s for h in HEADLESS_RED) and "no deck object for" in s


def mean_of(xs: list) -> float | None:
    xs = [x for x in xs if isinstance(x, int | float)]
    return statistics.mean(xs) if xs else None


def tally(rs: list[dict]) -> dict:
    c = defaultdict(int)
    for r in rs:
        o = r.get("outcome")
        if o == "win":
            c["a_wins" if r.get("a_won") else "b_wins"] += 1
        else:
            # S153: "draw" (both decks short on equal mastery) is its own column,
            # never a win for either side, and never in the decided rate.
            c[o or "error"] += 1
    a, b = c["a_wins"], c["b_wins"]
    n = a + b
    lo, hi = wilson(a, n)
    rounds = [r.get("round", 0) for r in rs if r.get("outcome") == "win"]
    cpu = [r.get("cpu_s", 0) for r in rs]
    return {
        "games": len(rs),
        "a_wins": a,
        "b_wins": b,
        "draw": c["draw"],
        "capped": c["capped"],
        "stuck": c["stuck"],
        "error": c["error"],
        "timeout": c["timeout"],
        "decided": n,
        "a_rate": (a / n) if n else None,
        "ci95": [lo, hi],
        "p_vs_half": binom_p_two_sided(a, n),
        "rounds_mean": statistics.mean(rounds) if rounds else None,
        "rounds_median": statistics.median(rounds) if rounds else None,
        "cpu_mean": statistics.mean(cpu) if cpu else None,
        "cpu_max": max(cpu) if cpu else None,
    }


def pair_tally(rs: list[dict]) -> dict:
    by_pair = defaultdict(list)
    for r in rs:
        by_pair[r["pair"]].append(r)
    out = {"a_swept": 0, "split": 0, "b_swept": 0, "with_draw": 0, "incomplete": 0}
    for games in by_pair.values():
        # S153: a pair holding a drawn game is neither swept nor split.
        if len(games) == 2 and any(g.get("outcome") == "draw" for g in games):
            out["with_draw"] += 1
            continue
        if len(games) != 2 or any(g.get("a_won") is None for g in games):
            out["incomplete"] += 1
            continue
        wins = sum(1 for g in games if g["a_won"])
        out["a_swept" if wins == 2 else "split" if wins == 1 else "b_swept"] += 1
    return out


def level_checks(rs: list[dict], a: str, b: str) -> dict:
    """Did the levels apply, and did the non-normal side branch on its level?"""
    played = [r for r in rs if r.get("outcome") != "error" or r.get("ticks", 0) > 0]
    not_applied = [r["n"] for r in played if r.get("levels_applied") is not True]
    canary = [r for r in played if r.get("level_canary")]
    exercised = 0
    for r in canary:
        hits = r.get("level_hits") or {}
        seats = []
        for pk, side_key in (("player1", "p1"), ("player2", "p2")):
            side = r.get(side_key) or {}
            if side.get("level", "normal") != "normal":
                seats.append(pk)
        if seats and all(((hits.get(pk) or {}).get("total") or 0) > 0 for pk in seats):
            exercised += 1
    nonnormal = BOT_LEVEL.get(a, a) != "normal" or BOT_LEVEL.get(b, b) != "normal"
    share = (exercised / len(canary)) if canary else None
    return {
        "games": len(played),
        "not_applied": not_applied,
        "canary_present": len(canary),
        "exercised": exercised,
        "exercised_share": share,
        "level_exercised": (not nonnormal)
        or (share is not None and share >= CANARY_SHARE and len(canary) == len(played)),
    }


def seat_counters(probe_seat: dict) -> dict:
    """One seat's S104 counters from its res.probe row (claims_by_round folded to totals)."""
    out = {k: probe_seat.get(k) for k in COUNTER_KEYS if k in probe_seat}
    # first_blood_round 0 = "no kill this game": left out of the mean (the mean is over games with a kill).
    if not out.get("first_blood_round"):
        out["first_blood_round"] = None
    claims = [c for c in probe_seat.get("claims_by_round") or [] if isinstance(c, int | float)]
    out["claims"] = sum(claims)
    for i in range(3):
        out[f"claims_r{i + 1}"] = claims[i] if i < len(claims) else 0
    return out


def counter_summary(rs: list[dict]) -> dict:
    """S104: the mean per game of every positional counter, side A vs side B, over the games that carry
    them (res.probe with the S104 fields). Absent from old rows: {"games": 0}."""
    rows_a, rows_b = [], []
    for r in rs:
        probe = r.get("probe") or {}
        a_seat = r.get("a_seat")
        b_seat = "player2" if a_seat == "player1" else "player1"
        pa, pb = probe.get(a_seat), probe.get(b_seat)
        if isinstance(pa, dict) and isinstance(pb, dict) and "lone_commits" in pa:
            rows_a.append(seat_counters(pa))
            rows_b.append(seat_counters(pb))
    out = {"games": len(rows_a), "a": {}, "b": {}}
    for k in COUNTER_KEYS:
        out["a"][k] = mean_of([x.get(k) for x in rows_a])
        out["b"][k] = mean_of([x.get(k) for x in rows_b])
    return out


SETUP_SCHEMA = """
games.jsonl "setup" (S192, scripts/bot_match/setup_probe.lua). Seats are "player1" (Red) / "player2" (Blue);
corners are 1..4 = Config.DEPLOYMENT_CORNERS (1 = (+15,+15), 2 = (-15,+15), 3 = (+15,-15), 4 = (-15,-15));
distances in inches, board x/z in [-15, 15]. An empty Lua table arrives as [].
  complete      true once placement finished (the board snapshot was taken)
  placements    [{kind: terrain|husk, guid, by: seat}] in confirm order
  terrain_first / husk_first   the seat that placed the first terrain piece / the first husk
  terrain       [{index, order, guid, name, owner (the bag's seat), placed_by, x, z, rotation_y, radius,
                  bounds [min_x, min_z, max_x, max_z], polygons [[[x, z], ..]], regions [{kind: tall|short,
                  polygon}], skills ["Name level"], flags {tall, short, hazardous, obscuring}}]
  husks         [{label A.., id, guid, x, z, placed_by, order}] in placement order
  race          [4 x {margin, nearer, husks}] per corner c: mean over husks of dist(opposite, h) - dist(c, h)
                (> 0: the husks sit nearer c), husks strictly nearer c
  bid           {player1: {card, cost}, player2: {card, cost}, tie, winner: seat (after a tie's roll-off),
                 hands: {seat: [{card, cost}]} at the bid}
  reward        what the bid winner took: "deployment_zone" or "initiative";  chooser: the seat that picked the corner
  zones         {player1: corner, player2: corner} as deployed;  initiative: the round-1 holder
                (bid / reward / chooser / zones / initiative are absent when the game ended before the bid)
  targets       {after_husks|bid|final: {seat: {corner, first, turns}}} read from Bot._setup_target for this
                game's epoch ({} for a seat with no target: only a setup-v2 seat picks one; Bot.setup_target is
                never called). S194: corner = the target of the seat's LAST placement turn (re-chosen at each),
                first = its first turn's (the terrain's aim), turns = how many times it was chosen
  eval          {after_husks|bid: SetupEval.snapshot({})} = {corners: [4 x {value, terms}], husks: [{id,
                pos {x, z}, dist [c], first, margin, race [c], hold [c]}]} (lua/setup_eval.lua)
  v2            the setup-v2 canary: {wrapped, player1: {on, off}, player2: {on, off}} = how many calls of
                Bot.setup_v2(seat) answered true / false (wrapped false: the bot has no Bot.setup_v2)
  faults        probe faults (last_fault: the last one)
  cpu_place / cpu_setup   CPU seconds from the game's start to the end of placement / to the corner choice
                (S194; absent where the harness has no os.clock)
Corner lists: a Lua array of four arrives as a JSON list, corner c at index c-1 (index 0 = corner 1); an array
with a hole (e.g. dist[c] nil for a corner that cannot reach a husk) arrives as an OBJECT keyed by the corner
number as a string ("1".."4", the missing ones absent). Readers take both (eval_corner, setup_dossier.py
per_corner); the dossier always writes an object keyed "1".."4" with null for a missing corner.
""".strip()


def _corner_of(v) -> int | None:
    return v if isinstance(v, int) and 1 <= v <= 4 else None


def eval_corner(snap, corner: int) -> dict | None:
    """One corner's row of a SetupEval.snapshot(): snap.corners as a list (corner c at index c-1) or a dict
    keyed by the corner number. None when absent."""
    corners = snap.get("corners") if isinstance(snap, dict) else None
    if isinstance(corners, list) and 0 < corner <= len(corners):
        row = corners[corner - 1]
    elif isinstance(corners, dict):
        row = corners.get(str(corner)) or corners.get(corner)
    else:
        row = None
    return row if isinstance(row, dict) else None


def eval_race_margin(snap, corner: int) -> float | None:
    """SetupEval's husk race for a corner: the mean over snap.husks rows of race[c] (dist[opposite] - dist[c]
    by path, inches; +/- race_cap when only one side reaches), each clamped to SetupEval.W.race_cap = 8 as
    corner_value does. None when the snapshot has no husk rows."""
    rows = snap.get("husks") if isinstance(snap, dict) else None
    vals = []
    for row in rows if isinstance(rows, list) else []:
        race = row.get("race") if isinstance(row, dict) else None
        v = None
        if isinstance(race, list) and len(race) >= corner:
            v = race[corner - 1]
        elif isinstance(race, dict):
            v = race.get(str(corner))
        if isinstance(v, int | float):
            vals.append(max(-8.0, min(8.0, float(v))))
    return statistics.mean(vals) if vals else None


def setup_summary(rs: list[dict]) -> dict:
    """S192: per side, over the games whose setup probe completed: how often its setup bid won, the mean card
    cost it bid, what it took when it won, the corner it deployed in, the husk race margin of that corner
    (geometric, setup.race; and SetupEval's, when the snapshot carries one), and whether it got its target."""
    out: dict = {"games": 0}
    sides = {s: defaultdict(list) for s in ("a", "b")}
    for r in rs:
        su = r.get("setup")
        if not isinstance(su, dict) or not su.get("complete"):
            continue
        out["games"] += 1
        a_seat = r.get("a_seat")
        seat_of = {"a": a_seat, "b": "player2" if a_seat == "player1" else "player1"}
        bid = su.get("bid") if isinstance(su.get("bid"), dict) else {}
        zones = su.get("zones") if isinstance(su.get("zones"), dict) else {}
        race = su.get("race") if isinstance(su.get("race"), list) else []
        ev = (su.get("eval") or {}).get("bid") if isinstance(su.get("eval"), dict) else None
        targets = su.get("targets") if isinstance(su.get("targets"), dict) else {}
        for side, seat in seat_of.items():
            d = sides[side]
            mine = bid.get(seat) if isinstance(bid.get(seat), dict) else {}
            if bid.get("winner"):
                d["won"].append(1 if bid.get("winner") == seat else 0)
                if bid.get("winner") == seat:
                    d["reward"].append(su.get("reward") or "?")
            if isinstance(mine.get("cost"), int | float):
                d["cost"].append(mine["cost"])
            if bid.get("tie"):
                d["tie"].append(1)
            c = _corner_of(zones.get(seat))
            if c:
                d["corner"].append(c)
                d["chose"].append(1 if su.get("chooser") == seat else 0)
                row = race[c - 1] if len(race) >= c and isinstance(race[c - 1], dict) else {}
                if isinstance(row.get("margin"), int | float):
                    d["race"].append(row["margin"])
                em = eval_race_margin(ev, c)
                if em is not None:
                    d["eval_race"].append(em)
                tgt = first = None
                for when in ("bid", "final", "after_husks"):
                    t = (targets.get(when) or {}) if isinstance(targets.get(when), dict) else {}
                    t = t.get(seat) if isinstance(t.get(seat), dict) else {}
                    tgt = tgt or _corner_of(t.get("corner"))
                    first = first or _corner_of(t.get("first"))
                if tgt:
                    d["target_hit"].append(1 if tgt == c else 0)
                if first:
                    d["first_hit"].append(1 if first == c else 0)
            v2 = su.get("v2") if isinstance(su.get("v2"), dict) else {}
            row = v2.get(seat) if isinstance(v2.get(seat), dict) else None
            if v2.get("wrapped") and row is not None:
                d["v2_games"].append(1 if (row.get("on") or 0) > 0 else 0)
    for side, d in sides.items():
        n_won = len(d["won"])
        out[side] = {
            "bids": n_won,
            "bid_won": sum(d["won"]),
            "bid_won_rate": (sum(d["won"]) / n_won) if n_won else None,
            "bid_cost_mean": mean_of(d["cost"]),
            "ties": len(d["tie"]),
            "reward_when_won": dict(Counter(d["reward"])),
            "corner_taken": {str(k): v for k, v in sorted(Counter(d["corner"]).items())},
            "picked_corner": sum(d["chose"]),
            "race_margin_mean": mean_of(d["race"]),
            "eval_race_margin_mean": mean_of(d["eval_race"]),
            "target_known": len(d["target_hit"]),
            "target_hit": sum(d["target_hit"]),
            "first_target_known": len(d["first_hit"]),
            "first_target_hit": sum(d["first_hit"]),
            "v2_canary_games": len(d["v2_games"]),
            "v2_games": sum(d["v2_games"]),
        }
    return out


def expected_v2(args, side: str) -> bool:
    """Should a side play setup v2? Its setup_v2 flag when given, else the bot's default: on for the hard key
    (menu "Normal") only, never for a remote seat (lua/bot.lua Bot.setup_v2)."""
    fl = side_flags(args, side)
    if "setup_v2" in fl:
        return bool(fl["setup_v2"]) and getattr(args, side) == "hard" and not getattr(args, f"{side}_remote", False)
    return getattr(args, side) == "hard" and not getattr(args, f"{side}_remote", False)


def setup_v2_checks(rs: list[dict], args) -> dict:
    """S192: the setup-v2 canary. Applies when either side names setup_v2 in its flags: then over every game
    whose setup probe completed, the side expected to play v2 must have Bot.setup_v2 answer true at least once,
    and the other side never. A game without the canary (the probe could not wrap Bot.setup_v2) fails."""
    applies = any("setup_v2" in side_flags(args, s) for s in ("a", "b"))
    out = {"applies": applies, "expected": {s: expected_v2(args, s) for s in ("a", "b")}, "games": 0, "bad": []}
    if not applies:
        out["ok"] = True
        return out
    for r in rs:
        su = r.get("setup")
        if not isinstance(su, dict) or not su.get("complete"):
            continue
        out["games"] += 1
        a_seat = r.get("a_seat")
        seat_of = {"a": a_seat, "b": "player2" if a_seat == "player1" else "player1"}
        v2 = su.get("v2") if isinstance(su.get("v2"), dict) else {}
        for side, seat in seat_of.items():
            row = v2.get(seat) if isinstance(v2.get(seat), dict) else None
            if not v2.get("wrapped") or row is None:
                out["bad"].append(f"#{r.get('n')} {side.upper()}: no canary")
                continue
            ran = (row.get("on") or 0) > 0
            if ran != out["expected"][side]:
                out["bad"].append(f"#{r.get('n')} {side.upper()}: v2 {'ran' if ran else 'never ran'}")
    out["ok"] = out["games"] > 0 and not out["bad"]
    return out


def summarise(rs: list[dict], args) -> dict:
    out = {"all": tally(rs)}
    out["counters"] = counter_summary(rs)
    out["setup"] = setup_summary(rs)
    out["by_a_seat"] = {seat: tally([r for r in rs if r["a_seat"] == seat]) for seat in ("player1", "player2")}
    pairs = defaultdict(list)
    for r in rs:
        pairs[f"{r['a_seeker']} vs {r['b_seeker']}"].append(r)
    out["by_seeker_pair"] = {k: tally(v) for k, v in sorted(pairs.items())}
    # S96 (M7): A's win rate by A's own seeker (the per-seeker Hard bar).
    by_a = defaultdict(list)
    for r in rs:
        by_a[r["a_seeker"]].append(r)
    out["by_a_seeker"] = {k: tally(v) for k, v in sorted(by_a.items())}
    out["pairs"] = pair_tally(rs)
    reasons = defaultdict(int)
    for r in rs:
        if r.get("outcome") == "win":
            reasons[r.get("reason") or "?"] += 1
    out["win_reasons"] = dict(reasons)
    out["wins_by_seat"] = {
        pk: sum(1 for r in rs if r.get("outcome") == "win" and r.get("winner") == pk) for pk in ("player1", "player2")
    }
    decided = [r for r in rs if r.get("outcome") == "win"]
    out["health"] = {
        "decided_with_tick_errors": sum(1 for r in decided if (r.get("tick_errors") or 0) > 0),
        "decided_with_non_benign_red": sum(1 for r in decided if non_benign_red(r)),
        "games_with_benign_red": sum(
            1 for r in rs if any(any(b in s for b in BENIGN_RED) for s in r.get("red_lines") or [])
        ),
        "games_with_attention": sum(1 for r in rs if (r.get("attention") or 0) > 0),
        "attention_total": sum(r.get("attention") or 0 for r in rs),
        "attention_not_headless": sum(real_attention(r) for r in rs),
        "games_with_attention_not_headless": sum(1 for r in rs if real_attention(r) > 0),
        "wait_leftover_games": sum(1 for r in rs if (r.get("wait_leftover") or 0) > 0),
        "wait_after_drain_nonzero": sum(1 for r in rs if (r.get("wait_after_drain") or 0) > 0),
    }
    terr = [r.get("terrain") or {} for r in rs]
    cnt = [r.get("counters") or {} for r in rs]
    out["terrain"] = {
        "on": not args.no_terrain,
        "placed_mean": mean_of([t.get("placed") for t in terr]),
        "placed_min": min((t.get("placed", 0) for t in terr), default=None),
        "with_regions_mean": mean_of([t.get("with_regions") for t in terr]),
        "games_with_terrain": sum(1 for t in terr if (t.get("placed") or 0) > 0),
        "obscuring_blocked_mean": mean_of([c.get("obscuring_blocked") for c in cnt]),
        "los_blocked_mean": mean_of([c.get("los_blocked") for c in cnt]),
        "band_blocked_mean": mean_of([c.get("band_blocked") for c in cnt]),
        "hazard_lines_mean": mean_of([c.get("hazard_lines") for c in cnt]),
        "games_with_hazard": sum(1 for c in cnt if (c.get("hazard_lines") or 0) > 0),
        "games_with_obscuring_block": sum(1 for c in cnt if (c.get("obscuring_blocked") or 0) > 0),
        "base_real_mean": mean_of([c.get("base_real") for c in cnt]),
        "base_fallback_mean": mean_of([c.get("base_fallback") for c in cnt]),
        "base_missing": sorted({m for r in rs for m in r.get("base_missing") or []}),
    }
    out["levels"] = level_checks(rs, args.a, args.b)
    # S92 (Stage 3a): position casts and point skills answered, by name.
    uses = defaultdict(int)
    resolved = defaultdict(int)
    for r in rs:
        for _pk, rec in (r.get("position_uses") or {}).items():
            for name, k in (rec.get("tags") or {}).items():
                uses[name] += k
        for _pk, rec in (r.get("position_resolved") or {}).items():
            for name, k in (rec.get("tags") or {}).items():
                resolved[name] += k
    out["position_uses"] = dict(sorted(uses.items()))
    out["position_resolved"] = dict(sorted(resolved.items()))
    out["position_uses_games"] = sum(
        1 for r in rs if any((rec.get("total") or 0) > 0 for rec in (r.get("position_uses") or {}).values())
    )
    # S92 (M5 stage 3b): the new answers delivered, summed over every game.
    answers = defaultdict(int)
    for r in rs:
        for k, v in (r.get("answer_counts") or {}).items():
            answers[k] += int(v or 0)
    out["answer_counts"] = dict(sorted(answers.items()))
    # S93 (M6 S1): items equipped per level, mulligans, contested initiative
    # bids -- the m6_* tags of the same counters, regrouped.
    games = max(1, len(rs))
    equips = {
        k[len("m6_equip_") :]: v for k, v in answers.items() if k.startswith("m6_equip_") and k != "m6_equip_refused"
    }
    out["m6"] = {
        "equips": dict(sorted(equips.items())),
        "equips_per_game": round(sum(equips.values()) / games, 2),
        "equip_refused": answers.get("m6_equip_refused", 0),
        "games_with_equip": sum(
            1
            for r in rs
            if any(k.startswith("m6_equip_") and k != "m6_equip_refused" for k in (r.get("answer_counts") or {}))
        ),
        "mulligans": {k[len("m6_mulligan_") :]: v for k, v in sorted(answers.items()) if k.startswith("m6_mulligan_")},
        "bids": {k[len("m6_bid_") :]: v for k, v in sorted(answers.items()) if k.startswith("m6_bid_")},
    }
    out["setup_v2"] = setup_v2_checks(rs, args)
    t = out["all"]
    lo = t["ci95"][0]
    if args.a != args.b:
        # A level against another level: the level bar (the Wilson lower bound clears BAR).
        out["bar"] = {
            "kind": "level",
            "bar": BAR,
            "wilson_lower": lo if t["decided"] else None,
            "point": t["a_rate"],
            "met": bool(t["decided"]) and lo >= BAR,
        }
    elif identities_differ(args):
        # S192: an equal-level A/B run (new play vs old): A must win at least half its decided games (the
        # point estimate; the Wilson bound and p are reported beside it, not gated on).
        out["bar"] = {
            "kind": "a_b",
            "bar": AB_BAR,
            "wilson_lower": lo if t["decided"] else None,
            "point": t["a_rate"],
            "met": bool(t["decided"]) and t["a_rate"] >= AB_BAR,
        }
    else:
        out["bar"] = {"kind": "control", "bar": None, "wilson_lower": None, "point": t["a_rate"], "met": None}
    return out


def policy_summary(rs: list[dict]) -> dict:
    """Learned policy stage 1: the policy seats' decisions over a run (each game's res.policy)."""
    ps = [r.get("policy") for r in rs if isinstance(r.get("policy"), dict)]
    dec = sum(p.get("decisions") or 0 for p in ps)
    return {
        "games": len(ps),
        "decisions": dec,
        "differ": sum(p.get("differ") or 0 for p in ps),
        "differ_share": round(sum(p.get("differ") or 0 for p in ps) / dec, 4) if dec else None,
        "overrides": sum(p.get("overrides") or 0 for p in ps),
        "override_share": round(sum(p.get("overrides") or 0 for p in ps) / dec, 4) if dec else None,
        "fallbacks": sum(p.get("fallbacks") or 0 for p in ps),
        "faults": sum(p.get("faults") or 0 for p in ps),
        "mode": sorted({p.get("mode") or "full" for p in ps}),
        "picks": _sum_counts(p.get("picks") for p in ps),
        "kind_changes": _sum_counts(p.get("kind_changes") for p in ps),
        "blocked": _sum_counts(p.get("blocked") for p in ps),
        "picks_by_ap": {
            ap: _sum_counts(
                (p.get("picks_by_ap") or {}).get(ap) if isinstance(p.get("picks_by_ap"), dict) else None for p in ps
            )
            for ap in ("2", "1", "0")
        },
    }


def end_rates(by_ap: dict) -> str:
    """The share of "end" among the policy seat's picks per AP at the menu."""
    parts = []
    for ap in ("2", "1", "0"):
        d = by_ap.get(ap) or {}
        n = sum(d.values())
        if n:
            parts.append(f"AP {ap}: {d.get('end', 0) / n:.0%} end of {n}")
    return "; ".join(parts) or "no picks"


def intent_summary(rs: list[dict]) -> dict:
    """The intent seats over a run (each game's res.intent: recorder.lua in_stats)."""
    ps = [r.get("intent") for r in rs if isinstance(r.get("intent"), dict)]
    tot: dict = {"games": len(ps)}
    for k in ("activations", "menus", "waited", "below_p", "not_allowed", "fallbacks", "overrides", "faults"):
        tot[k] = sum(p.get(k) or 0 for p in ps)
    for k in ("predicted", "constrained", "consistent"):
        agg: Counter = Counter()
        for p in ps:
            agg.update(p.get(k) or {})
        tot[k] = dict(agg.most_common())
    tot["consistent_share"] = {
        it: round(tot["consistent"].get(it, 0) / n, 3) for it, n in tot["constrained"].items() if n
    }
    tot["override_share"] = round(tot["overrides"] / tot["menus"], 4) if tot["menus"] else None
    return tot


def lookahead_summary(rs: list[dict]) -> dict:
    """The look-ahead seats over a run (each game's res.lookahead)."""
    ps = [r.get("lookahead") for r in rs if isinstance(r.get("lookahead"), dict)]
    dec = sum(p.get("decisions") or 0 for p in ps)
    br = sum(p.get("branches") or 0 for p in ps)
    return {
        "games": len(ps),
        "decisions": dec,
        "overrides": sum(p.get("overrides") or 0 for p in ps),
        "override_share": round(sum(p.get("overrides") or 0 for p in ps) / dec, 4) if dec else None,
        "branches": br,
        "branches_per_decision": round(br / dec, 2) if dec else None,
        "candidates_per_decision": round(sum(p.get("candidates") or 0 for p in ps) / dec, 2) if dec else None,
        "branch_s_per_game": round(sum(p.get("branch_s") or 0 for p in ps) / len(ps), 1) if ps else None,
        "rolled": sum(p.get("rolled") or 0 for p in ps),
        "opp_reaction_menus": sum(p.get("opp_reaction_menus") or 0 for p in ps),
        "opp_reactions": sum(p.get("opp_reactions") or 0 for p in ps),
        "opp_prompts": sum(p.get("opp_prompts") or 0 for p in ps),
        "digest_violations": sum(p.get("digest_violations") or 0 for p in ps),
        "d2_decisions": sum(p.get("d2_decisions") or 0 for p in ps),
        "d2_branches_per_decision": round(sum(p.get("d2_branches") or 0 for p in ps) / dec, 2) if dec else None,
        "d2_changed": sum(p.get("d2_changed") or 0 for p in ps),
        "opp_hand_plays": sum(p.get("opp_hand_plays") or 0 for p in ps),
        "opp_prompt_types": _sum_counts(p.get("opp_prompt_types") for p in ps),
        "faults": sum(p.get("faults") or 0 for p in ps),
        "picks": _sum_counts(p.get("picks") for p in ps),
        "kind_changes": _sum_counts(p.get("kind_changes") for p in ps),
    }


def _sum_counts(dicts) -> dict:
    """Add up {key: count} tables (an empty Lua table may arrive as [])."""
    out: dict = {}
    for d in dicts:
        if isinstance(d, dict):
            for k, v in d.items():
                out[k] = out.get(k, 0) + (v or 0)
    return dict(sorted(out.items(), key=lambda t: -t[1]))


def record_summary(rs: list[dict]) -> dict:
    """Learned policy stage 0: the decision record's size and cost over a run (each game's res.record)."""
    recs = [r.get("record") for r in rs if isinstance(r.get("record"), dict)]
    dec = sum(x.get("decisions") or 0 for x in recs)
    cand = sum(x.get("cand_total") or 0 for x in recs)
    cpu = sum(x.get("cpu_s") or 0 for x in recs)
    game_cpu = sum(r.get("cpu_s") or 0 for r in rs if isinstance(r.get("record"), dict))
    return {
        "games": len(recs),
        "games_missing": len(rs) - len(recs),
        "rows": sum(x.get("rows") or 0 for x in recs),
        "decisions": dec,
        "cand_min": min((x["cand_min"] for x in recs if x.get("cand_min") is not None), default=None),
        "cand_max": max((x["cand_max"] for x in recs if x.get("cand_max") is not None), default=None),
        "cand_mean": round(cand / dec, 2) if dec else None,
        "single_candidate": sum(x.get("single_candidate") or 0 for x in recs),
        "explored": sum(x.get("explored") or 0 for x in recs),
        "cpu_s": round(cpu, 2),
        "cpu_share": f"{cpu / game_cpu * 100:.1f}% of game CPU" if game_cpu else "n/a",
        "validate_calls": sum(x.get("validate_calls") or 0 for x in recs),
        "los_calls": sum(x.get("los_calls") or 0 for x in recs),
        "faults": sum(x.get("faults") or 0 for x in recs),
        "dead_dropped": sum(x.get("dead_dropped") or 0 for x in recs),
        "last_faults": [x.get("last_fault") for x in recs if x.get("last_fault")][:5],
    }


def fmt_rate(t: dict) -> str:
    if not t["decided"]:
        return "  n/a"
    lo, hi = t["ci95"]
    return f"{t['a_rate'] * 100:5.1f}% [{lo * 100:4.1f}-{hi * 100:4.1f}] p={t['p_vs_half']:.3f}"


def print_setup(s: dict) -> None:
    """S192: one line per side: the setup bid, the corner, the husk race of that corner."""
    if not s.get("games"):
        return

    def f(x, pct=False):
        if x is None:
            return "n/a"
        return f"{x * 100:.0f}%" if pct else f"{x:.2f}"

    print(f"setup (S192), over {s['games']} games with a complete setup probe:")
    for side in ("a", "b"):
        x = s.get(side) or {}
        tgt = f", target corner got {x['target_hit']}/{x['target_known']}" if x.get("target_known") else ""
        if x.get("first_target_known"):
            tgt += f" (first turn's target {x['first_target_hit']}/{x['first_target_known']})"
        if x.get("v2_canary_games"):
            tgt += f", setup v2 ran in {x['v2_games']}/{x['v2_canary_games']}"
        ev = f", SetupEval race {f(x['eval_race_margin_mean'])}" if x.get("eval_race_margin_mean") is not None else ""
        print(
            f"  {side.upper()}: bid won {x.get('bid_won')}/{x.get('bids')} ({f(x.get('bid_won_rate'), True)}), "
            f"mean bid cost {f(x.get('bid_cost_mean'))}, ties {x.get('ties')}, took when won "
            f"{x.get('reward_when_won')}; corners {x.get('corner_taken')} (picked {x.get('picked_corner')}); "
            f"husk race margin of its corner {f(x.get('race_margin_mean'))} in{ev}{tgt}"
        )


def print_counters(c: dict, args) -> None:
    """S104: one line per positional counter, mean per game, side A vs side B."""
    if not c.get("games"):
        return
    print(
        f"positional counters, mean per game over {c['games']} games (game.lua install_probe defines each; "
        "first_blood_round over the games with a kill):"
    )

    # --a-off / --b-off and --a-flags / --b-flags runs (A == B, new play vs old): each side's identity.
    la, lb = f"A {side_label(args, 'a')}", f"B {side_label(args, 'b')}"
    w = max(12, len(la), len(lb))
    print(f"  {'':20s} {la:>{w}s} {lb:>{w}s} {'A minus B':>{w}s}")

    def f(x):
        return "n/a" if x is None else f"{x:.2f}"

    for k in COUNTER_KEYS:
        a, b = c["a"].get(k), c["b"].get(k)
        d = None if a is None or b is None else a - b
        print(f"  {k:20s} {f(a):>{w}s} {f(b):>{w}s} {('n/a' if d is None else f'{d:+.2f}'):>{w}s}")


def print_table(summary: dict, args, lua: str, wall: float, verdict: bool) -> None:
    t = summary["all"]
    print()
    print(
        f"A = {side_label(args, 'a')}   B = {side_label(args, 'b')}   games = {t['games']}   "
        f"terrain = {not args.no_terrain}   lua = {lua}"
    )
    print(
        f"{'':28s} {'A win':>6s} {'B win':>6s} {'draw':>5s} {'capped':>7s} {'stuck':>6s} {'error':>6s} {'tmout':>6s}"
        "  A rate (decided) [Wilson 95%]"
    )

    def row(label: str, x: dict) -> None:
        print(
            f"{label[:28]:28s} {x['a_wins']:6d} {x['b_wins']:6d} {x.get('draw', 0):5d} {x['capped']:7d} {x['stuck']:6d} "
            f"{x['error']:6d} "
            f"{x['timeout']:6d}  {fmt_rate(x)}"
        )

    row("all", t)
    row("A at Red (p1)", summary["by_a_seat"]["player1"])
    row("A at Blue (p2)", summary["by_a_seat"]["player2"])
    if args.by_seeker:
        print("by seeker pair (A seeker vs B seeker):")
        for k, x in summary["by_seeker_pair"].items():
            row("  " + k, x)
    if getattr(args, "by_a_seeker", False):
        print("by A seeker (B drawn from the whole pool):")
        for k, x in summary["by_a_seeker"].items():
            row("  " + k, x)
    p = summary["pairs"]
    print(
        f"pairs: A swept {p['a_swept']}  split {p['split']}  B swept {p['b_swept']}  with a draw {p['with_draw']}"
        f"  incomplete {p['incomplete']}"
    )
    rm, rmed = t["rounds_mean"], t["rounds_median"]
    print(f"rounds (decided): mean {rm if rm is None else round(rm, 2)}  median {rmed}")
    print(
        f"cpu/game: mean {t['cpu_mean']:.2f} s  max {t['cpu_max']:.2f} s   wall {wall:.1f} s on {args.workers} workers"
    )
    print(f"win reasons: {summary['win_reasons']}   wins by seat: {summary['wins_by_seat']}")
    print_setup(summary.get("setup") or {})
    print_counters(summary.get("counters") or {}, args)
    print(
        f"position casts / point skills: sent {summary.get('position_uses')}  "
        f"resolved {summary.get('position_resolved')}  (games with any: {summary.get('position_uses_games')})"
    )
    ac = summary.get("answer_counts") or {}
    print(f"new answers delivered (S92): { {k: v for k, v in ac.items() if not k.startswith('m6_')} }")
    m6 = summary.get("m6") or {}
    print(
        f"deploy (S93): equips {m6.get('equips')} ({m6.get('equips_per_game')}/game, "
        f"{m6.get('games_with_equip')} games, refused {m6.get('equip_refused')})  "
        f"mulligans {m6.get('mulligans')}  initiative bids {m6.get('bids')}"
    )
    # S93 (M6 stage 2): the relic actives by name, Runefold, Spell Recall, the
    # card-chain skills and the relic claims that differ from the first offered.
    relics = {k[len("m6_relic:") :]: v for k, v in ac.items() if k.startswith("m6_relic:")}
    print(
        f"M6 relics/legacy (S93): actives {relics}  runefold {ac.get('m6_runefold', 0)}  "
        f"spell recall {ac.get('m6_spell_recall', 0)}  reforge {ac.get('m6_reforge', 0)}  "
        f"necromancy {ac.get('m6_necromancy', 0)}  claims off the first offered {ac.get('m6_claim_other', 0)}"
    )

    # S93 (M6 stage 3): nonzero push / pull answers and the silent-pick hooks
    # that differed from the engine's old default (Bot._answer_counts m6_*).
    def mean_in(kind):
        n = ac.get(f"m6_{kind}", 0)
        return "n/a" if not n else f"{ac.get(f'm6_{kind}_inches', 0) / n:.2f}"

    print(
        f"M6 forced moves: pushes {ac.get('m6_push', 0)} (mean {mean_in('push')} in), "
        f"pulls {ac.get('m6_pull', 0)} (mean {mean_in('pull')} in); chooser picks changed: "
        f"Essence Burst {ac.get('m6_essence_diff', 0)}, Enforce Balance {ac.get('m6_enforce_diff', 0)}, "
        f"trigger order {ac.get('m6_order_diff', 0)}"
    )
    h = summary["health"]
    print(
        f"health: decided games with tick errors {h['decided_with_tick_errors']}, with non-benign red lines "
        f"{h['decided_with_non_benign_red']}; games with the benign Reload refusal {h['games_with_benign_red']}; "
        f"wait leftovers {h['wait_leftover_games']} (after drain {h['wait_after_drain_nonzero']}); "
        f"attention signals {h['attention_total']} in {h['games_with_attention']} games "
        f"({h['attention_not_headless']} in {h['games_with_attention_not_headless']} games beyond the "
        f"fake world's no-card lines)"
    )
    tr = summary["terrain"]

    def f(x):
        return "n/a" if x is None else f"{x:.2f}"

    print(
        f"terrain: on={tr['on']} placed/game mean {f(tr['placed_mean'])} (min {tr['placed_min']}), with regions "
        f"{f(tr['with_regions_mean'])}; games with terrain {tr['games_with_terrain']}"
    )
    print(
        f"  per game: LoS blocks {f(tr['los_blocked_mean'])}, move-band blocks {f(tr['band_blocked_mean'])}, "
        f"Obscuring blocks {f(tr['obscuring_blocked_mean'])} (in {tr['games_with_obscuring_block']} games), "
        f"Hazardous hits {f(tr['hazard_lines_mean'])} (in {tr['games_with_hazard']} games)"
    )
    print(
        f"  base radii: real {f(tr['base_real_mean'])}/game, fallback {f(tr['base_fallback_mean'])}/game, "
        f"missing models {tr['base_missing']}"
    )
    lv = summary["levels"]
    share = lv["exercised_share"]
    print(
        f"levels: applied in {lv['games'] - len(lv['not_applied'])}/{lv['games']}; canary present in "
        f"{lv['canary_present']}, non-normal side exercised in {lv['exercised']}"
        f"{'' if share is None else f' ({share * 100:.0f}%)'}"
    )
    sv = summary.get("setup_v2") or {}
    if sv.get("applies"):
        print(
            f"setup-v2 canary: expected A {'on' if sv['expected']['a'] else 'off'}, B "
            f"{'on' if sv['expected']['b'] else 'off'}; checked {sv['games']} games -> "
            f"{'OK' if sv['ok'] else 'FAILED ' + str(sv['bad'][:6])}"
        )
    if args.a == args.b:
        if identities_differ(args):
            # S192: the A/B identity of an equal-level run is its --*-off keys and its --*-flags.
            b = summary["bar"]
            if b["wilson_lower"] is not None:
                print(
                    f"A/B run: A ({side_label(args, 'a')}) beats B ({side_label(args, 'b')}) in "
                    f"{b['point'] * 100:.1f}% of decided games [Wilson 95% {b['wilson_lower'] * 100:.1f}-"
                    f"{summary['all']['ci95'][1] * 100:.1f}%]; p vs 50% = {summary['all']['p_vs_half']:.3f}"
                )
                if verdict:
                    print(
                        f"verdict: A/B bar {AB_BAR * 100:.0f}% (point estimate) -> "
                        f"{'BAR MET' if b['met'] else 'bar NOT met'}"
                    )
                else:
                    print("verdict: withheld (a gate failed, below)")
            return
        print("verdict: control run (A == B) -- no bar applies")
        return
    if not verdict:
        return
    b = summary["bar"]
    if b["wilson_lower"] is None:
        print("verdict: no decided games")
        return
    print(
        f"verdict: A rate {b['point'] * 100:.1f}% vs bar {BAR * 100:.0f}% (point estimate "
        f"{'>=' if b['point'] >= BAR else '<'} bar); Wilson lower bound {b['wilson_lower'] * 100:.1f}% -> "
        f"{'BAR MET' if b['met'] else 'bar NOT met'}"
    )


# ---------------------------------------------------------------------------
# Main.
# ---------------------------------------------------------------------------


def selftest(lua: str) -> int:
    """Stats sanity, pairing (seats AND levels swap), and one real game."""
    lo, hi = wilson(20, 40)
    assert 0.34 < lo < 0.36 and 0.64 < hi < 0.66, (lo, hi)
    assert abs(binom_p_two_sided(20, 40) - 1.0) < 1e-9
    assert binom_p_two_sided(28, 40) < 0.02
    keys = seeker_keys()
    assert len(keys) >= 10, keys
    ns = argparse.Namespace(
        a="hard",
        b="easy",
        games=3,
        seed=1,
        seekers="",
        a_seekers="",
        max_rounds=25,
        timeout=60,
        no_terrain=False,
        workers=1,
        batch=2,
    )
    jobs = plan_jobs(ns, keys)
    assert len(jobs) == 4, "odd --games rounds UP to whole pairs"
    j0, j1 = jobs[0], jobs[1]
    assert (j0["a_seat"], j1["a_seat"]) == ("player1", "player2")
    assert j0["seed"] == j1["seed"] and j0["pair"] == j1["pair"]
    # A's level and seeker follow A across the seat swap.
    assert j0["p1"] == f"{j0['a_seeker']}:hard" and j0["p2"] == f"{j0['b_seeker']}:easy", j0
    assert j1["p2"] == f"{j0['a_seeker']}:hard" and j1["p1"] == f"{j0['b_seeker']}:easy", j1
    # S96 (M7): --a-seekers pins A's seeker only; unset, the draw is unchanged.
    ns.games = 40

    def old_draw(seed, pool, pairs):
        # The pre-M7 planner's RNG calls, verbatim: a seed, then A, then B.
        r = random.Random(seed)
        out = []
        for _ in range(pairs):
            game_seed = r.randrange(1, 2**31 - 1)
            out.append((game_seed, r.choice(pool), r.choice(pool)))
        return out

    def new_draw(jobs):
        return [(j["seed"], j["a_seeker"], j["b_seeker"]) for j in jobs if j["a_seat"] == "player1"]

    for seed, seekers in ((1, ""), (7, "griza,liena,auric")):
        ns.seed, ns.seekers, ns.a_seekers = seed, seekers, ""
        pool = seekers.split(",") if seekers else keys
        want = old_draw(seed, pool, 20)
        assert new_draw(plan_jobs(ns, keys)) == want, "an empty --a-seekers changes nothing"
        legacy = argparse.Namespace(**{k: v for k, v in vars(ns).items() if k != "a_seekers"})
        assert new_draw(plan_jobs(legacy, keys)) == want, "no a_seekers attribute: the old draw"
    ns.seed, ns.seekers = 1, ""
    ns.a_seekers = "griza"
    pinned = plan_jobs(ns, keys)
    assert all(j["a_seeker"] == "griza" for j in pinned), "A drawn from --a-seekers only"
    assert len({j["b_seeker"] for j in pinned}) > 1, "B still draws from the whole pool"
    by_a = summarise([{**j, "outcome": "win", "a_won": True, "winner": j["a_seat"]} for j in pinned], ns)
    assert list(by_a["by_a_seeker"]) == ["griza"] and by_a["by_a_seeker"]["griza"]["a_wins"] == 40
    # S153: a draw is its own column, never a win for either side, and its pair is "with a draw".
    drawn = [
        {"pair": 0, "outcome": "draw", "winner": None, "a_won": None},
        {"pair": 0, "outcome": "win", "winner": "player1", "a_won": True},
    ]
    t = tally(drawn)
    assert (t["draw"], t["a_wins"], t["b_wins"], t["decided"]) == (1, 1, 0, 1), t
    assert pair_tally(drawn)["with_draw"] == 1
    ns.games, ns.a_seekers = 3, ""

    # Level gates on synthetic rows: the hard side must have canary hits.
    def row(n, hard_seat, hits, applied=True):
        lv = {"player1": "normal", "player2": "normal"}
        lv[hard_seat] = "hard"
        return {
            "n": n,
            "outcome": "win",
            "ticks": 9,
            "levels_applied": applied,
            "level_canary": True,
            "p1": {"level": lv["player1"]},
            "p2": {"level": lv["player2"]},
            "level_hits": {hard_seat: {"total": hits}} if hits else {},
        }

    good = [row(i, "player1" if i % 2 == 0 else "player2", 3) for i in range(10)]
    assert level_checks(good, "hard", "normal")["level_exercised"]
    bad = good[:8] + [row(8, "player1", 0), row(9, "player2", 0)]
    assert not level_checks(bad, "hard", "normal")["level_exercised"], "80% < 90%"
    assert level_checks(good[:9] + [row(9, "player2", 0, applied=False)], "hard", "normal")["not_applied"] == [9]
    assert level_checks([{**g, "level_canary": False} for g in good], "hard", "normal")["level_exercised"] is False
    assert level_checks([{**g, "level_canary": False} for g in good], "normal", "normal")["level_exercised"]
    # S192: seat flags -- parsing, the worker's argument, identity with equal levels.
    assert parse_flags("setup_v2=1, x=0,n=3,f=0.5,s=abc,t=true") == {
        "setup_v2": True,
        "x": False,
        "n": 3,
        "f": 0.5,
        "s": "abc",
        "t": True,
    }
    assert parse_flags("") == {} and parse_flags(None) == {}
    assert parse_flags("setup_v2=no") == {"setup_v2": False} and parse_flags("setup_v2=none") == {"setup_v2": False}
    assert parse_flags("setup_v2=yes") == {"setup_v2": True} and parse_flags("other=nope") == {"other": "nope"}
    for bad in ("setup_v2", "=1", "a b=1", "k=v;rm", "setup_v2=nope", "setup_v2=2"):
        try:
            parse_flags(bad)
        except SystemExit:
            continue
        raise AssertionError(f"bad flag accepted: {bad!r}")
    assert flags_arg({"setup_v2": True, "a": False, "n": 2}) == "a=0,n=2,setup_v2=1"
    eq = argparse.Namespace(a="hard", b="hard", a_off="", b_off="", a_flags="setup_v2=1", b_flags="setup_v2=0")
    assert identities_differ(eq) and side_label(eq, "a") == "hard [setup_v2=1]"
    assert run_side_name(eq, "a") == "hard+setup_v2-1"
    assert not identities_differ(argparse.Namespace(a="hard", b="hard", a_off="", b_off="", a_flags="", b_flags=""))
    # setup_summary on synthetic rows: A (Red, then Blue) wins the bid, takes corner 1 / 4.
    race = [{"margin": 2.0}, {"margin": 0.0}, {"margin": 0.0}, {"margin": -2.0}]
    syn = []
    for a_seat, corner in (("player1", 1), ("player2", 4)):
        b_seat = "player2" if a_seat == "player1" else "player1"
        syn.append(
            {
                "a_seat": a_seat,
                "setup": {
                    "complete": True,
                    "bid": {a_seat: {"card": "X", "cost": 4}, b_seat: {"card": "Y", "cost": 1}, "winner": a_seat},
                    "reward": "deployment_zone",
                    "chooser": a_seat,
                    "zones": {a_seat: corner, b_seat: 5 - corner},
                    "race": race,
                    "targets": {"bid": {a_seat: {"corner": corner, "first": 5 - corner}, b_seat: []}},
                    "eval": {"bid": {"husks": [{"race": [1.5, 0, 0, -1.5]}, {"race": [20, 0, 0, -20]}]}},
                },
            }
        )
    ss = setup_summary(syn)
    assert ss["games"] == 2 and ss["a"]["bid_won"] == 2 and ss["b"]["bid_won"] == 0, ss
    assert ss["a"]["bid_cost_mean"] == 4 and ss["a"]["reward_when_won"] == {"deployment_zone": 2}, ss
    assert ss["a"]["corner_taken"] == {"1": 1, "4": 1} and ss["a"]["picked_corner"] == 2, ss
    assert ss["a"]["race_margin_mean"] == 0.0 and ss["b"]["race_margin_mean"] == 0.0, ss
    assert ss["a"]["target_hit"] == 2 and ss["a"]["target_known"] == 2 and ss["b"]["target_known"] == 0, ss
    assert ss["a"]["first_target_hit"] == 0 and ss["a"]["first_target_known"] == 2, ss
    assert ss["a"]["eval_race_margin_mean"] == 0.0 and ss["b"]["eval_race_margin_mean"] == 0.0, ss
    snap = syn[0]["setup"]["eval"]["bid"]
    assert eval_race_margin(snap, 1) == 4.75 and eval_race_margin(snap, 4) == -4.75, "clamped to +/- 8"
    assert eval_race_margin({"husks": []}, 1) is None and eval_race_margin(None, 1) is None
    # The setup-v2 canary: A flagged on, B off; the A seat must answer true, the B seat never.
    ab = argparse.Namespace(
        a="hard", b="hard", a_off="", b_off="", a_flags="setup_v2=1", b_flags="setup_v2=0", no_terrain=False
    )
    assert expected_v2(ab, "a") and not expected_v2(ab, "b")
    assert not expected_v2(argparse.Namespace(a="normal", a_flags="setup_v2=1"), "a"), "v2 is the hard key's only"

    def canary_row(n, a_seat, on_a, on_b, wrapped=True):
        b_seat = "player2" if a_seat == "player1" else "player1"
        v2 = {"wrapped": wrapped, a_seat: {"on": on_a, "off": 1}, b_seat: {"on": on_b, "off": 5}}
        return {"n": n, "a_seat": a_seat, "setup": {"complete": True, "v2": v2}}

    good_c = [canary_row(0, "player1", 3, 0), canary_row(1, "player2", 2, 0)]
    assert setup_v2_checks(good_c, ab)["ok"], setup_v2_checks(good_c, ab)
    for broken in (
        [canary_row(0, "player1", 0, 0)],  # the flagged side never ran v2
        [canary_row(0, "player1", 3, 1)],  # the unflagged side did
        [canary_row(0, "player1", 3, 0, wrapped=False)],  # no canary
        [],  # no game to check
    ):
        assert not setup_v2_checks(broken, ab)["ok"], broken
    off = argparse.Namespace(a="hard", b="easy", a_off="", b_off="", a_flags="", b_flags="")
    assert setup_v2_checks([], off) == {
        "applies": False,
        "expected": {"a": True, "b": False},
        "games": 0,
        "bad": [],
        "ok": True,
    }
    # The bar: a level run gates on BAR; an equal-level A/B run on AB_BAR (point estimate); a control on none.
    won = [
        {
            "n": i,
            "pair": i // 2,
            "a_seat": "player1",
            "a_seeker": "x",
            "b_seeker": "y",
            "outcome": "win",
            "a_won": i % 5 != 0,
            "winner": "player1",
        }
        for i in range(10)
    ]
    assert summarise(won, ab)["bar"]["kind"] == "a_b" and summarise(won, ab)["bar"]["bar"] == AB_BAR
    assert summarise(won, ab)["bar"]["met"] is True
    lvl = argparse.Namespace(**{**vars(ab), "b": "easy"})
    assert summarise(won, lvl)["bar"]["kind"] == "level" and summarise(won, lvl)["bar"]["bar"] == BAR
    ctl = argparse.Namespace(**{**vars(ab), "a_flags": "", "b_flags": ""})
    assert summarise(won, ctl)["bar"]["kind"] == "control" and summarise(won, ctl)["bar"]["met"] is None
    # A real seat-swapped pair with flags: both games write a complete setup probe, and the flags follow A.
    ns.a, ns.b, ns.seekers = "normal", "normal", "sigrith"
    ns.a_flags, ns.b_flags = "setup_v2=1", "setup_v2=0"
    ns.workers, ns.batch, ns.timeout = 2, 1, 150  # a Normal game takes 10-55 s of CPU
    rs = run_jobs(lua, plan_jobs(ns, keys)[:2], ns, progress=False)
    for r in rs:
        print(json.dumps({k: r.get(k) for k in ("outcome", "winner", "reason", "round", "cpu_s", "a_seat")}))
        assert r["outcome"] in ("win", "capped"), r
        assert (r.get("terrain") or {}).get("placed", 0) > 0, "terrain was placed"
        b_seat = "player2" if r["a_seat"] == "player1" else "player1"
        sf = r.get("seat_flags") or {}
        assert sf.get(r["a_seat"]) == {"setup_v2": True} and sf.get(b_seat) == {"setup_v2": False}, sf
        assert r["a_flags"] == {"setup_v2": True} and r["b_flags"] == {"setup_v2": False}, r["a_flags"]
        su = r.get("setup") or {}
        assert su.get("complete") and not su.get("faults"), su.get("last_fault")
        assert len(su.get("terrain") or []) == r["terrain"]["placed"], "every terrain piece in the probe"
        assert len(su.get("husks") or []) == 4 and all(h.get("placed_by") for h in su["husks"]), su.get("husks")
        assert su["bid"]["winner"] in ("player1", "player2") and su.get("reward") in ("deployment_zone", "initiative")
        z = su.get("zones") or {}
        assert {z.get("player1"), z.get("player2")} in ({1, 4}, {2, 3}), z
        assert len(su.get("race") or []) == 4
        ev = (su.get("eval") or {}).get("after_husks") or {}
        assert len(ev.get("corners") or []) == 4 and len(ev.get("husks") or []) == 4, "SetupEval snapshot taken"
        assert all(isinstance(c.get("value"), int | float) for c in ev["corners"]), ev["corners"]
        # The "normal" key never plays setup v2, flag or not: the canary is there and reads off for both seats,
        # and no seat has a target corner (the probe reads Bot._setup_target, never picks one).
        v2 = su.get("v2") or {}
        assert v2.get("wrapped") and v2["player1"]["on"] == 0 and v2["player2"]["on"] == 0, v2
        assert v2["player1"]["off"] + v2["player2"]["off"] > 0, v2
        for when, t in (su.get("targets") or {}).items():
            assert not any((t or {}).get(pk) for pk in ("player1", "player2")), (when, t)
    summary = summarise(rs, ns)
    assert summary["setup"]["games"] == 2, summary["setup"]
    assert summary["setup_v2"]["applies"] and summary["setup_v2"]["ok"], summary["setup_v2"]
    print("selftest OK")
    return 0


PURITY = ROOT / "scripts" / "bot_match" / "purity.lua"
PURITY_LEVELS = ("hard", "normal", "easy", "punisher")
PURITY_DEADLINE = 600


def plan_purity(n: int, seed: int, keys: list[str]) -> list[dict]:
    """N games covering every seeker on both sides and every level pairing, in turn."""
    rng = random.Random(seed)
    jobs = []
    for i in range(n):
        s1 = keys[i % len(keys)]
        s2 = keys[(i * 3 + 1) % len(keys)]
        l1 = PURITY_LEVELS[i % len(PURITY_LEVELS)]
        l2 = PURITY_LEVELS[(i // len(PURITY_LEVELS) + i + 1) % len(PURITY_LEVELS)]
        jobs.append(dict(n=i, seed=rng.randrange(1, 2**31 - 1), p1=f"{s1}:{l1}", p2=f"{s2}:{l2}"))
    return jobs


def run_purity_batch(lua: str, batch: list[dict], args, tmpdir: Path) -> list[dict]:
    listing = tmpdir / f"purity_{batch[0]['n']}.txt"
    with open(listing, "w", encoding="utf-8") as f:
        for j in batch:
            f.write(f"{j['n']} {j['seed']} {j['p1']} {j['p2']}\n")
    # The deadline is timing, and timing is not replayable: a deadline that cuts a game off at a different
    # step in each run reads as a divergence. The purity check therefore gives every game PURITY_DEADLINE
    # (the tracer's memory digest is slow), and a game that still times out is inconclusive, not a failure.
    deadline = max(args.timeout, PURITY_DEADLINE)
    cmd = [lua, str(PURITY), f"games={listing}", f"max_rounds={args.max_rounds}", f"deadline={deadline}"]
    wall = 3 * (deadline + 30) * len(batch) + 60
    try:
        proc = subprocess.run(
            cmd, cwd=ROOT, capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=wall, check=False
        )
        out, err = proc.stdout, proc.stderr
    except subprocess.TimeoutExpired as e:
        raw = e.stdout or b""
        out = raw.decode("utf-8", errors="replace") if isinstance(raw, bytes) else raw
        err = "worker wall-clock timeout"
    got = {}
    for line in out.splitlines():
        if line.startswith("{"):
            try:
                r = json.loads(line)
            except json.JSONDecodeError:
                continue
            got[int(r.get("id", -1))] = r
    return [got.get(j["n"]) or {"id": j["n"], "error": f"worker died: {(err or '').strip()[-300:]}"} for j in batch]


def purity_check(lua: str, args) -> int:
    """Learned policy stage 0: does recording (explore 0) change play? The same N games, each batch in one
    deterministic process: plain / plain / recorded; the first divergent step per game."""
    jobs = plan_purity(args.purity_check, args.seed, seeker_keys())
    batch_size = max(1, args.batch)
    batches = [jobs[i : i + batch_size] for i in range(0, len(jobs), batch_size)]
    t0 = time.time()
    rs = []
    with (
        tempfile.TemporaryDirectory(prefix="bot_purity_") as td,
        ThreadPoolExecutor(max_workers=max(1, args.workers)) as ex,
    ):
        futs = [ex.submit(run_purity_batch, lua, b, args, Path(td)) for b in batches]
        for f in as_completed(futs):
            rs.extend(f.result())
            print(f"  {len(rs)}/{len(jobs)} games", flush=True)
    rs.sort(key=lambda r: int(r.get("id", 0)))
    broken = [r for r in rs if "error" in r]
    ok = [r for r in rs if "error" not in r]
    timed = [r for r in ok if any((x or {}).get("outcome") == "timeout" for x in r["results"])]
    ok = [r for r in ok if r not in timed]
    clean = [r for r in ok if not r["plain_vs_plain"]]
    noisy = [r for r in ok if r["plain_vs_plain"]]
    bad = [r for r in clean if r["plain_vs_recorded"] or r.get("memory_vs_recorded")]
    for r in rs:
        if "error" in r:
            print(f"game {r['id']}: {r['error']}")
            continue
        flag = "" if not r["plain_vs_recorded"] else f"  RECORDED DIVERGES at step {r['plain_vs_recorded']}"
        if r.get("memory_vs_recorded"):
            flag += f"  MEMORY DIVERGES at step {r['memory_vs_recorded']} ({r.get('memory_key')})"
        res0 = r["results"][0]
        print(
            f"game {r['id']:>3} {r['p1']:>20s} vs {r['p2']:<20s} steps {r['steps']} "
            f"plain/plain {r['plain_vs_plain'] or 'same'} plain/rec {r['plain_vs_recorded'] or 'same'} "
            f"{res0.get('outcome')}:{res0.get('winner')} decisions {r.get('record_decisions')}{flag}"
        )
        if r["plain_vs_recorded"]:
            print(f"    plain:    {r.get('at_plain')}\n    recorded: {r.get('at_recorded')}")
    levels = sorted({x.split(":")[1] for r in ok for x in (r["p1"], r["p2"])})
    seekers = sorted({x.split(":")[0] for r in ok for x in (r["p1"], r["p2"])})
    same_rec = sum(1 for r in ok if not r["plain_vs_recorded"])
    same_mem = sum(1 for r in ok if not r.get("memory_vs_recorded"))
    print(
        f"purity: {len(rs)} games ({len(broken)} broken, {len(timed)} timed out: inconclusive); "
        f"plain==plain {len(clean)}/{len(ok)}; "
        f"plain==recorded {same_rec}/{len(ok)} (play), {same_mem}/{len(ok)} (bot memories); "
        f"recorded diverges where plain is clean: {len(bad)}; "
        f"levels {levels}; seekers {len(seekers)}; wall {time.time() - t0:.0f} s"
    )
    if args.out:
        args.out.mkdir(parents=True, exist_ok=True)
        with open(args.out / "purity.jsonl", "w", encoding="utf-8") as f:
            for r in rs:
                f.write(json.dumps(r, sort_keys=True) + "\n")
    if bad:
        print("PURITY FAILED: recording changed play or the bot's memories", file=sys.stderr)
        return 1
    if broken or noisy or timed:
        print("purity inconclusive: a plain replay differed from itself or a worker died", file=sys.stderr)
        return 2
    return 0


def gzip_records(d: Path) -> int:
    """--record-gzip: game_<n>.jsonl -> game_<n>.jsonl.gz (build_table.py reads both)."""
    import gzip

    n = 0
    for p in sorted(d.glob("game_*.jsonl")):
        with open(p, "rb") as src, gzip.open(str(p) + ".gz", "wb", compresslevel=6) as dst:
            shutil.copyfileobj(src, dst)
        p.unlink()
        n += 1
    return n


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--a", default="normal", choices=LEVELS, help="level of bot A")
    ap.add_argument("--b", default="normal", choices=LEVELS, help="level of bot B")
    ap.add_argument("--a-off", default="", help="comma-separated Bot.TUNE keys side A plays WITHOUT (old play)")
    ap.add_argument("--b-off", default="", help="comma-separated Bot.TUNE keys side B plays WITHOUT (old play)")
    ap.add_argument(
        "--a-flags",
        dest="a_flags",
        default="",
        help="S192: comma-separated key=value bot flags for side A's seat (Bot.seat_flags[seat], e.g. setup_v2=1); "
        "they follow A across the seat swap, and with --a == --b they are the A/B identity",
    )
    ap.add_argument("--b-flags", dest="b_flags", default="", help="as --a-flags, for side B")
    ap.add_argument(
        "--games",
        type=int,
        default=40,
        help="games to play; played as seat-swapped pairs, so an odd number is rounded UP",
    )
    ap.add_argument("--seed", type=int, default=1, help="master seed for game seeds and seeker draws")
    ap.add_argument("--workers", type=int, default=max(1, min(4, (os.cpu_count() or 2) - 1)))
    ap.add_argument("--batch", type=int, default=5, help="games per worker process")
    ap.add_argument("--seekers", default="", help="comma-separated seeker keys to draw from (default: all)")
    ap.add_argument(
        "--no-terrain",
        dest="no_terrain",
        action="store_true",
        help="play on an open board (default: each seat's live-captured terrain)",
    )
    ap.add_argument("--max-rounds", dest="max_rounds", type=int, default=25)
    ap.add_argument("--timeout", type=int, default=60, help="per-game CPU deadline in seconds")
    ap.add_argument(
        "--a-seekers",
        dest="a_seekers",
        default="",
        help="comma-separated seeker keys side A draws from (default: the --seekers pool); B is unaffected",
    )
    ap.add_argument("--by-seeker", dest="by_seeker", action="store_true", help="print the per-seeker-pair rows")
    ap.add_argument(
        "--by-a-seeker", dest="by_a_seeker", action="store_true", help="print A's win rate by A's own seeker"
    )
    ap.add_argument(
        "--record",
        action="store_true",
        help="learned policy stage 0: write every bot seat's 'where does this unit end up' decisions, with "
        "candidates, features and the outcome trail, to <out>/decisions/game_<n>.jsonl "
        "(scripts/bot_match/recorder.lua; scripts/policy/build_table.py reads them)",
    )
    ap.add_argument(
        "--explore",
        type=float,
        default=0.0,
        help="with --record: the share of recorded decisions answered with a recorded candidate drawn by "
        "--explore-mode (the recorder's own RNG stream; default 0 = the bot's own choice, no draw made)",
    )
    ap.add_argument(
        "--explore-mode",
        dest="explore_mode",
        default="grouped",
        choices=("grouped", "uniform"),
        help="with --explore: 'grouped' (default) draws one of the groups no-move / bot-offered / other "
        "(raw + wide) with equal probability, then a candidate in it; 'uniform' draws one candidate",
    )
    ap.add_argument(
        "--record-gzip",
        dest="record_gzip",
        action="store_true",
        help="with --record: gzip each game's record after the run (game_<n>.jsonl.gz)",
    )
    ap.add_argument(
        "--deterministic",
        action="store_true",
        help="play every game deterministically (game.lua Game.set_deterministic: the spells.lua id clock and "
        "the terrain search's slice clock off). Replays within one process; not across processes (Lua's "
        "string hash seed differs per process)",
    )
    ap.add_argument(
        "--a-policy",
        dest="a_policy",
        default=None,
        help="learned policy stage 1: side A plays its 'where does this unit end up' decisions by this "
        "model.lua (scripts/policy/train.py), the rest by its --a bot level",
    )
    ap.add_argument("--b-policy", dest="b_policy", default=None, help="as --a-policy, for side B")
    ap.add_argument(
        "--policy-margin",
        dest="policy_margin",
        type=float,
        default=None,
        help="a policy seat overrides the bot's own first answer only when the top score beats the bot pick's "
        "score by at least this much (default 0: always the argmax)",
    )
    ap.add_argument(
        "--a-lookahead",
        dest="a_lookahead",
        default=None,
        help="side A plays every recorded action menu by look-ahead: each candidate played to the end of the unit's "
        "activation (branch.lua), the result valued by this value model directory (scripts/policy/study9.py), "
        "the best played; implies --rng lua",
    )
    ap.add_argument("--b-lookahead", dest="b_lookahead", default=None, help="as --a-lookahead, for side B")
    ap.add_argument(
        "--a-intent",
        dest="a_intent",
        default=None,
        help="side A is the intent seat: at the first action menu of each activation the model in this directory "
        "(model.lua + meta.json; scripts/policy/intent_features.py's grammar) predicts the activation's intent and "
        "every menu of it plays the bot's first answer consistent with it (scripts/bot_match/intent.lua)",
    )
    ap.add_argument("--b-intent", dest="b_intent", default=None, help="as --a-intent, for side B")
    ap.add_argument(
        "--intent-mode",
        dest="intent_mode",
        choices=("plan", "replan"),
        default=None,
        help="intent seat: plan = keep the activation's intent (default); replan = predict again at every menu",
    )
    ap.add_argument(
        "--intent-allow",
        dest="intent_allow",
        default=None,
        help="intent seat: only these intents (comma-separated) may override; any other leaves the bot alone "
        "(default: all, mode full)",
    )
    ap.add_argument(
        "--intent-min-p",
        dest="intent_min_p",
        type=float,
        default=None,
        help="intent seat: a prediction below this probability leaves the bot alone (default 0)",
    )
    ap.add_argument(
        "--intent-debug",
        dest="intent_debug",
        action="store_true",
        help="intent seat: write the model's inputs and probabilities on each predicting menu's decision row "
        "(intent_debug; with --record)",
    )
    ap.add_argument("--la-k", dest="la_k", type=int, default=None, help="look-ahead: dice seeds per branch that rolled")
    ap.add_argument("--la-n", dest="la_n", type=int, default=None, help="look-ahead: fan / raw candidates added")
    ap.add_argument(
        "--la-leak",
        dest="la_leak",
        choices=("full", "own"),
        default=None,
        help="look-ahead: full = the opponent's swift reactions inside a branch by the bot (its real hand); own = "
        "answered decline",
    )
    ap.add_argument("--la-debug", dest="la_debug", action="store_true", help="look-ahead: check every restore")
    ap.add_argument(
        "--la-depth",
        dest="la_depth",
        type=int,
        choices=(1, 2),
        default=None,
        help="look-ahead: 1 = to the end of the unit's activation (default); 2 = on through the opponent's next "
        "activation, for the top --la-m candidates by the depth-1 value",
    )
    ap.add_argument("--la-m", dest="la_m", type=int, default=None, help="look-ahead depth 2: candidates (default 3)")
    ap.add_argument(
        "--la-true-dice",
        dest="la_true_dice",
        action="store_true",
        help="look-ahead: branch on the real game's own dice continuation (clairvoyant: the branch rolls exactly "
        "what the real game is about to roll); off by default, every branch on an offset stream",
    )
    ap.add_argument(
        "--rng",
        choices=("c", "lua"),
        default=None,
        help="the dice generator: c (Lua's own, default) or lua (branch.lua's table-held one; a look-ahead seat "
        "needs it, and a control run beside one should use it too)",
    )
    ap.add_argument(
        "--policy-mode",
        dest="policy_mode",
        choices=("full", "kind", "spot"),
        default=None,
        help="learned policy: what a policy seat's model decides -- full: its argmax (default); kind: the KIND "
        "of answer (the bot's own answer of that kind plays it when there is one); spot: among the candidates "
        "of the bot's own first answer's kind",
    )
    ap.add_argument(
        "--policy-kind-allow",
        dest="policy_kind_allow",
        default=None,
        help="learned policy, kind mode: a comma list of transitions from>to (the bot's kind > the played "
        "kind, e.g. move>end,end>move); an override making any other transition plays the bot's first answer",
    )
    ap.add_argument(
        "--purity-check",
        dest="purity_check",
        type=int,
        default=0,
        metavar="N",
        help="learned policy stage 0: play N games (mixed levels, every seeker) three times each in one "
        "deterministic process -- plain, plain, recorded -- and report the first divergent step; exit 1 when "
        "plain-vs-recorded diverges in a game whose plain-vs-plain is clean",
    )
    ap.add_argument(
        "--a-remote",
        dest="a_remote",
        action="store_true",
        help="S152: side A is a REMOTE seat answered by a scripted sink with the bot's own first answers "
        "(game.lua install_remote); every bot chooser for that seat is counted as a violation",
    )
    ap.add_argument("--b-remote", dest="b_remote", action="store_true", help="as --a-remote, for side B")
    ap.add_argument(
        "--a-scripted",
        dest="a_scripted",
        action="store_true",
        help="S152: side A is a scripted seat (a seeded pick among the bot's first three answers)",
    )
    ap.add_argument("--b-scripted", dest="b_scripted", action="store_true", help="as --a-scripted, for side B")
    ap.add_argument("--selftest", action="store_true")
    ap.add_argument("--out", type=Path, default=None, help="output dir (default: scripts/cache/bot_match/<stamp>)")
    args = ap.parse_args(argv)

    lua = find_lua()
    print(f"lua: {lua} ({lua_version(lua)})")
    if args.selftest:
        return selftest(lua)
    if args.purity_check:
        return purity_check(lua, args)

    keys = seeker_keys()
    side_flags(args, "a"), side_flags(args, "b")  # parse early: a bad flag stops before any game
    jobs = plan_jobs(args, keys)
    if len(jobs) != args.games:
        print(f"note: --games {args.games} rounded up to {len(jobs)} (whole seat-swapped pairs)")
    stamp = datetime.now(UTC).strftime("%Y%m%dT%H%M%SZ")
    out = args.out or (CACHE / f"{stamp}_{run_side_name(args, 'a')}_vs_{run_side_name(args, 'b')}")
    (out / "stuck").mkdir(parents=True, exist_ok=True)
    if not 0.0 <= args.explore <= 1.0:
        raise SystemExit("--explore is a probability in [0, 1]")
    if args.explore > 0 and not args.record:
        raise SystemExit("--explore needs --record (the recorder draws the explored candidates)")
    args.record_dir = None
    if args.record:
        args.record_dir = str((out / "decisions").resolve())
        args.run_name = out.name
        (out / "decisions").mkdir(parents=True, exist_ok=True)
    print(f"{len(jobs)} games -> {out}")
    t0 = time.time()
    rs = run_jobs(lua, jobs, args)
    wall = time.time() - t0
    with open(out / "games.jsonl", "w", encoding="utf-8") as f:
        for r in rs:
            slim = {k: v for k, v in r.items() if k not in ("trace_tail",)}
            f.write(json.dumps(slim, sort_keys=True) + "\n")
    for r in rs:
        if r.get("outcome") in ("stuck", "error", "timeout"):
            with open(out / "stuck" / f"{r['n']}.json", "w", encoding="utf-8") as f:
                json.dump(r, f, indent=2, sort_keys=True)
    summary = summarise(rs, args)
    summary["meta"] = {
        "a": args.a,
        "b": args.b,
        "a_off": args.a_off,
        "b_off": args.b_off,
        "a_flags": side_flags(args, "a"),
        "b_flags": side_flags(args, "b"),
        "a_label": side_label(args, "a"),
        "b_label": side_label(args, "b"),
        "games": len(rs),
        "seed": args.seed,
        "workers": args.workers,
        "seekers": args.seekers or "all",
        "a_seekers": args.a_seekers or "same",
        "terrain": not args.no_terrain,
        "max_rounds": args.max_rounds,
        "timeout": args.timeout,
        "lua": lua,
        "lua_version": lua_version(lua),
        "wall_s": wall,
    }
    lv = summary["levels"]
    gate = None
    # S192: an equal-level A/B run (sides differing by --*-off / --*-flags) needs its levels applied too.
    if (args.a != args.b or identities_differ(args)) and lv["not_applied"]:
        gate = (
            f"ERROR: levels did not apply in {len(lv['not_applied'])} game(s) (e.g. #{lv['not_applied'][:5]}); "
            "Bot.set_level / Bot.level missing or not sticking. No summary, no verdict."
        )
    elif not lv["level_exercised"]:
        gate = (
            f"LEVEL NOT EXERCISED: the non-normal side branched on its level (Bot._level_hits > 0) in "
            f"{lv['exercised']}/{lv['games']} games (canary present in {lv['canary_present']}); need >= "
            f"{CANARY_SHARE * 100:.0f}%. No verdict."
        )
    elif not summary["setup_v2"]["ok"]:
        sv = summary["setup_v2"]
        gate = (
            f"SETUP-V2 CANARY FAILED: expected A {'on' if sv['expected']['a'] else 'off'} / B "
            f"{'on' if sv['expected']['b'] else 'off'} (Bot.setup_v2 answering true at least once / never), over "
            f"{sv['games']} games with a setup probe: {sv['bad'][:8]}{' ...' if len(sv['bad']) > 8 else ''}. "
            "The A/B comparison did not compare what its flags say. No verdict."
        )
    summary["gate"] = gate
    if args.record and args.record_gzip:
        gzip_records(out / "decisions")
    if args.record:
        summary["record"] = record_summary(rs)
        summary["record"]["bytes"] = sum(p.stat().st_size for p in (out / "decisions").glob("game_*"))
        summary["meta"]["record"] = True
        summary["meta"]["explore"] = args.explore
        summary["meta"]["explore_mode"] = args.explore_mode
    summary["meta"]["deterministic"] = args.deterministic
    summary["meta"]["a_policy"] = args.a_policy
    summary["meta"]["b_policy"] = args.b_policy
    summary["meta"]["policy_mode"] = args.policy_mode
    summary["meta"]["policy_kind_allow"] = args.policy_kind_allow
    summary["meta"]["a_lookahead"] = args.a_lookahead
    summary["meta"]["b_lookahead"] = args.b_lookahead
    summary["meta"]["rng"] = "lua" if (args.rng == "lua" or args.a_lookahead or args.b_lookahead) else "c"
    if args.a_lookahead or args.b_lookahead:
        summary["lookahead"] = lookahead_summary(rs)
    summary["meta"]["a_intent"] = args.a_intent
    summary["meta"]["b_intent"] = args.b_intent
    summary["meta"]["intent_mode"] = args.intent_mode
    summary["meta"]["intent_allow"] = args.intent_allow
    summary["meta"]["intent_min_p"] = args.intent_min_p
    if args.a_intent or args.b_intent:
        summary["intent"] = intent_summary(rs)
    if args.a_policy or args.b_policy:
        summary["policy"] = policy_summary(rs)
    remote_rows = [r["remote"] for r in rs if isinstance(r.get("remote"), dict)]
    if remote_rows:
        keys = (
            "packets",
            "answered",
            "refusals_told",
            "refused_answers",
            "finals",
            "no_answer",
            "physical",
            "ownerless",
            "violations",
        )
        summary["remote"] = {k: sum(int(x.get(k) or 0) for x in remote_rows) for k in keys}
        summary["remote"]["games"] = len(remote_rows)
        summary["remote"]["violation_log"] = [v for x in remote_rows for v in (x.get("violation_log") or [])]
    summary["meta"]["a_remote"] = args.a_remote
    summary["meta"]["b_remote"] = args.b_remote
    summary["meta"]["a_scripted"] = args.a_scripted
    summary["meta"]["b_scripted"] = args.b_scripted
    with open(out / "summary.json", "w", encoding="utf-8") as f:
        json.dump(summary, f, indent=2, sort_keys=True)
    if gate and gate.startswith("ERROR"):
        print(gate, file=sys.stderr)
        return 2
    print_table(summary, args, lua, wall, verdict=gate is None)
    if summary.get("remote"):
        rm = summary["remote"]
        print(
            f"remote seats (S152): {rm['games']} games, {rm['packets']} packets, {rm['answered']} answered, "
            f"{rm['refusals_told']} refusals told, {rm['refused_answers']} answers refused, {rm['finals']} at the cap, "
            f"{rm['no_answer']} unanswerable, {rm['physical']} physical steps by the bot, "
            f"{rm['ownerless']} owner-less prompts answered by the policy; "
            f"VIOLATIONS (a bot chooser for the remote seat) {rm['violations']} {rm['violation_log'][:5]}"
        )
    if summary.get("policy"):
        pol = summary["policy"]
        print(
            f"policy seats (stage 1): {pol['decisions']} decisions in {pol['games']} games, the pick differs from "
            f"the bot's first answer in {pol['differ']} ({pol['differ_share']}), overrides {pol['overrides']} "
            f"({pol['override_share']}); fallbacks {pol['fallbacks']}, "
            f"faults {pol['faults']}; mode {'/'.join(pol['mode'])}; picks by kind {pol['picks']}; "
            f"kind changes {pol['kind_changes'] or '{}'}; blocked {pol['blocked'] or '{}'}; "
            f"{end_rates(pol['picks_by_ap'])}"
        )
    if summary.get("intent"):
        it = summary["intent"]
        print(
            f"intent seats: {it['activations']} activations ({it['waited']} waited past a first menu without a move), "
            f"{it['menus']} menus in {it['games']} games; predicted "
            f"{it['predicted']}; below min p {it['below_p']}, not allowed {it['not_allowed']}; constrained menus "
            f"{it['constrained']}, consistent share {it['consistent_share']}; fallbacks {it['fallbacks']}; "
            f"overrides of the bot's first answer {it['overrides']} ({it['override_share']}); faults {it['faults']}"
        )
    if summary.get("lookahead"):
        la = summary["lookahead"]
        print(
            f"look-ahead seats: {la['decisions']} decisions in {la['games']} games, overrides {la['overrides']} "
            f"({la['override_share']}), {la['candidates_per_decision']} candidates and {la['branches_per_decision']} "
            f"branches per decision, {la['branch_s_per_game']} s of branching per game; picks {la['picks']}; kind "
            f"changes {la['kind_changes'] or '{}'}; branches that rolled {la['rolled']}; opponent reaction windows "
            f"{la['opp_reaction_menus']} (reactions played from its hand {la['opp_reactions']}), opponent prompts "
            f"{la['opp_prompts']}; restore violations {la['digest_violations']}; faults {la['faults']}"
        )
        print(
            f"look-ahead depth 2: {la['d2_decisions']} decisions, {la['d2_branches_per_decision']} depth-2 branches "
            f"per decision, the depth-1 pick changed {la['d2_changed']} times; opponent cards from hand inside "
            f"branches {la['opp_hand_plays']}; opponent prompts by type {la['opp_prompt_types']}"
        )
    if args.record:
        rec = summary["record"]
        print(
            f"decision record (stage 0): {rec['decisions']} decisions, {rec['rows']} rows in {rec['games']} games "
            f"({rec['games_missing']} without a record); candidates per decision min {rec['cand_min']} / "
            f"mean {rec['cand_mean']} / max {rec['cand_max']}; explored {rec['explored']}; recorder CPU "
            f"{rec['cpu_s']} s ({rec['cpu_share']}); faults {rec['faults']}; "
            f"dead fallback candidates not built {rec['dead_dropped']}; "
            f"{rec['bytes'] / max(1, rec['games']) / 1e6:.2f} MB/game on disk -> {out / 'decisions'}"
        )
    if gate:
        print(gate, file=sys.stderr)
        return 3
    return 0


if __name__ == "__main__":
    sys.exit(main())
