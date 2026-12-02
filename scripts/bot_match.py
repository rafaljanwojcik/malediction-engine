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


def summarise(rs: list[dict], args) -> dict:
    out = {"all": tally(rs)}
    out["counters"] = counter_summary(rs)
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
    t = out["all"]
    lo = t["ci95"][0]
    out["bar"] = {
        "bar": BAR,
        "wilson_lower": lo if t["decided"] else None,
        "point": t["a_rate"],
        "met": bool(t["decided"]) and lo >= BAR,
    }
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


def print_counters(c: dict, args) -> None:
    """S104: one line per positional counter, mean per game, side A vs side B."""
    if not c.get("games"):
        return
    print(
        f"positional counters, mean per game over {c['games']} games (game.lua install_probe defines each; "
        "first_blood_round over the games with a kill):"
    )

    def side(name: str) -> str:
        # --a-off / --b-off runs (A == B, new play vs old): name the keys each side plays without.
        level = getattr(args, name, "")
        off = getattr(args, f"{name}_off", "") or ""
        return f"{name.upper()} {level}" + (f" -{off}" if off else "")

    la, lb = side("a"), side("b")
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
    print(f"A = {args.a}   B = {args.b}   games = {t['games']}   terrain = {not args.no_terrain}   lua = {lua}")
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
    if args.a == args.b:
        offs = (getattr(args, "a_off", "") or "", getattr(args, "b_off", "") or "")
        if offs[0] != offs[1]:
            b = summary["bar"]
            if b["wilson_lower"] is not None:
                print(
                    f"tuning run: A (without [{offs[0]}]) beats B (without [{offs[1]}]) in {b['point'] * 100:.1f}% "
                    f"of decided games; Wilson lower bound {b['wilson_lower'] * 100:.1f}%"
                )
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
    ns.a, ns.b, ns.seekers = "normal", "normal", "sigrith"
    rs = run_jobs(lua, plan_jobs(ns, keys)[:1], ns, progress=False)
    r = rs[0]
    print(json.dumps({k: r.get(k) for k in ("outcome", "winner", "reason", "round", "ticks", "cpu_s", "terrain")}))
    assert r["outcome"] in ("win", "capped"), r
    assert (r.get("terrain") or {}).get("placed", 0) > 0, "terrain was placed"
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
    jobs = plan_jobs(args, keys)
    if len(jobs) != args.games:
        print(f"note: --games {args.games} rounded up to {len(jobs)} (whole seat-swapped pairs)")
    stamp = datetime.now(UTC).strftime("%Y%m%dT%H%M%SZ")
    out = args.out or (CACHE / f"{stamp}_{args.a}_vs_{args.b}")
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
    if args.a != args.b and lv["not_applied"]:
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
