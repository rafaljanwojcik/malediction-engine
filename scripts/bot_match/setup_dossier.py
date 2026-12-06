"""Setup dossiers for the setup judge (S192): one JSON + one PNG per game of one or more bot_match runs.

Reads <run_dir>/games.jsonl (scripts/bot_match.py; each row's "setup" probe, bot_match.SETUP_SCHEMA) and draws
the 30" x 30" battlefield from above: the four deployment corners with their 6" zones, every terrain piece's
footprint (its tall / short regions shaded, labelled with name and abilities), the husks A.., the corner each seat
deployed in, and a caption with the setup bid, the reward taken and the husk distances. The JSON holds the same
facts as numbers, with every terrain ability's printed text.

Two modes:

- open (default): <run_dir>/dossier/game_<n>.json + .png for the session owner. Adds each seat's side (A / B),
  level and flags, the bot's own reading (SetupEval's corner values at the snapshot it was taken, the geometric
  husk race), each target corner the bot exposed (a dashed ring "T"), the seed and the result.
- --blind: for the judge. ONLY neutral facts: positions, footprints, tall / short regions, abilities, who placed
  what in which order, the bid and the hands it came from, the corners and initiative, and per husk two raw
  measurements from each corner (straight line, and the shortest walk around obstacles). No side, level, flag,
  seed, result, target corner, SetupEval value or term, and no derived "which corner is favoured" figure. The
  games of every run given are pooled, shuffled and named <pool>-01, <pool>-02, ... (the pool tag is --pool, by
  default a hash of the runs and the seed, so two pools never share an id). The blind folder holds only those
  <id>.png / <id>.json files; the key mapping each id to its run, game, seats and flags is written OUTSIDE it
  (--key; default <out>_key.json beside the folder).

Games whose setup probe never completed (placement did not finish) are dropped and counted per run; games that
ended before the setup bid or the corner pick are kept and marked ("setup_incomplete"), in the caption too.

The judge's rubric: docs/dev/setup_judge_rubric.md.

Usage:
    python scripts/bot_match/setup_dossier.py <run_dir> [<run_dir> ...] [--games N] [--blind] [--seed S]
        [--pool TAG] [--out DIR] [--key FILE] [--force]
    python scripts/bot_match/setup_dossier.py --selftest

Needs Pillow (pip install pillow).
"""

from __future__ import annotations

import argparse
import hashlib
import heapq
import json
import math
import random
import re
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SKILL_TEXTS = ROOT / "data" / "skill_taxonomy.json"

SEAT_COLOR = {"player1": "Red", "player2": "Blue"}
# Config.DEPLOYMENT_CORNERS (x, z); Config.DEPLOYMENT_ZONE_RADIUS; Config.BATTLEFIELD_BOUNDS.
CORNERS = {1: (15.0, 15.0), 2: (-15.0, 15.0), 3: (15.0, -15.0), 4: (-15.0, -15.0)}
OPPOSITE = {1: 4, 2: 3, 3: 2, 4: 1}
ZONE_R = 6.0
HALF = 15.0
HUSK_R = 0.4  # Placement.HUSK_BASE_RADIUS
CLAIM_R = 1.0  # Config.HUSK_CLAIM_RANGE
WALK_BASE_R = 1.2  # SetupEval.LARGE_BASE: the base the walking distances are measured for

# Drawing.
PX = 30  # pixels per inch
MARGIN = 60
BOARD_PX = int(2 * HALF * PX)
WIDTH = BOARD_PX + 2 * MARGIN
RGB = {
    "Red": (205, 45, 45),
    "Blue": (40, 90, 210),
    "board": (236, 232, 218),
    "grid": (214, 209, 192),
    "grid5": (180, 174, 155),
    "ink": (30, 30, 30),
    "husk": (90, 40, 110),
    "zone": (150, 150, 150),
}
# Terrain fill by card name (a stable palette; unknown names hash into it).
PALETTE = [(120, 170, 110), (190, 160, 90), (130, 150, 190), (170, 120, 160), (110, 170, 170), (200, 140, 110)]
BLIND_FILE = re.compile(r"^[A-Za-z0-9]+-\d+\.(png|json)$")


def color_of(seat: str | None) -> str | None:
    return SEAT_COLOR.get(seat or "")


def _corner(v) -> int | None:
    return v if isinstance(v, int) and 1 <= v <= 4 else None


def _dict(v) -> dict:
    return v if isinstance(v, dict) else {}


def _list(v) -> list:
    return v if isinstance(v, list) else []


def _num(v) -> float | None:
    return float(v) if isinstance(v, int | float) and not isinstance(v, bool) else None


def per_corner(v) -> dict:
    """A per-corner Lua array as it arrives in JSON -- a list (corner c at index c-1) or, when the array had a
    hole, an object keyed "1".."4" -- as an object keyed "1".."4" with None for a missing corner."""
    out = {}
    for c in range(1, 5):
        x = None
        if isinstance(v, list) and len(v) >= c:
            x = v[c - 1]
        elif isinstance(v, dict):
            x = v.get(str(c), v.get(c))
        out[str(c)] = x
    return out


def _r1(x: float | None) -> float | None:
    return None if x is None else round(x, 1)


# ---------------------------------------------------------------------------
# Terrain ability texts (data/skill_taxonomy.json).
# ---------------------------------------------------------------------------


_SKILLS: dict | None = None


def skill_text(skill: str) -> str | None:
    """ "Hazardous 3" -> the printed text of Hazardous at level 3 (or the only level printed), else None."""
    global _SKILLS
    if _SKILLS is None:
        try:
            _SKILLS = json.loads(SKILL_TEXTS.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            _SKILLS = {}
    m = re.match(r"^(.*?)(?:\s+(\d+))?$", skill.strip())
    name, level = (m.group(1), m.group(2)) if m else (skill, None)
    levels = _dict(_dict(_SKILLS.get(name)).get("levels"))
    if level and level in levels:
        return levels[level]
    if len(levels) == 1:
        return next(iter(levels.values()))
    return None


# ---------------------------------------------------------------------------
# The dossier JSON.
# ---------------------------------------------------------------------------


def target_corner(setup: dict, seat: str) -> int | None:
    for when in ("bid", "final", "after_husks"):
        t = _dict(_dict(_dict(setup.get("targets")).get(when)).get(seat))
        c = _corner(t.get("corner"))
        if c:
            return c
    return None


def eval_snapshot(setup: dict) -> tuple[str | None, dict]:
    """SetupEval's snapshot and when it was taken: at the bid when there is one, else after the husks."""
    ev = _dict(setup.get("eval"))
    for when in ("bid", "after_husks"):
        if _dict(ev.get(when)):
            return when, ev[when]
    return None, {}


def setup_gaps(setup: dict) -> list[str]:
    """What the probe never saw, in game order (an empty list: the setup ran to the corner pick)."""
    gaps = []
    bid = _dict(setup.get("bid"))
    if not bid.get("winner"):
        gaps.append("the setup bid (the game ended before it was resolved)")
    if not _dict(setup.get("zones")):
        gaps.append("the corner pick (the game ended before the corners were taken)")
    return gaps


def _point_in_poly(x: float, z: float, poly: list) -> bool:
    inside = False
    n = len(poly)
    for i in range(n):
        x1, z1 = poly[i]
        x2, z2 = poly[(i + 1) % n]
        if (z1 > z) != (z2 > z) and x < (x2 - x1) * (z - z1) / (z2 - z1) + x1:
            inside = not inside
    return inside


def _seg_dist(px: float, pz: float, a, b) -> float:
    ax, az = a
    dx, dz = b[0] - ax, b[1] - az
    ll = dx * dx + dz * dz
    t = 0.0 if ll == 0 else max(0.0, min(1.0, ((px - ax) * dx + (pz - az) * dz) / ll))
    return math.hypot(px - ax - t * dx, pz - az - t * dz)


WALK_GRID = 0.5
# 16 moves: the 8 neighbours plus the 8 knight moves (a route's length error stays within about 3%).
_MOVES = [
    (dx, dz) for dx in (-2, -1, 0, 1, 2) for dz in (-2, -1, 0, 1, 2) if (dx, dz) != (0, 0) and math.gcd(dx, dz) == 1
]


def walk_fields(terrain: list[dict], husks: list[dict]) -> tuple[dict, dict]:
    """The dossier's own walking measurement, independent of the bot's evaluator: a WALK_GRID lattice of base
    centres for a WALK_BASE_R base -- legal when the base is on the board and clear of every tall and short
    region and every husk (the obstacles the engine's movement routes around; no units are down) -- and from
    each corner the shortest lattice walk from any legal centre inside that corner's 6-inch zone. Returns
    ({corner: {cell: inches}}, {cell: (x, z)})."""
    polys = []
    for t in terrain:
        for rg in _list(t.get("regions")):
            pts = [
                (float(v[0]), float(v[1]))
                for v in _list(_dict(rg).get("polygon"))
                if isinstance(v, list) and len(v) >= 2 and _num(v[0]) is not None and _num(v[1]) is not None
            ]
            if len(pts) >= 3:
                xs, zs = [p[0] for p in pts], [p[1] for p in pts]
                polys.append((pts, min(xs), max(xs), min(zs), max(zs)))
    hk = [(_num(h.get("x")), _num(h.get("z"))) for h in husks]
    hk = [(x, z) for x, z in hk if x is not None and z is not None]
    n = int(round(2 * HALF / WALK_GRID)) + 1

    def legal(x: float, z: float) -> bool:
        if abs(x) > HALF - WALK_BASE_R + 1e-9 or abs(z) > HALF - WALK_BASE_R + 1e-9:
            return False
        for hx, hz in hk:
            if math.hypot(x - hx, z - hz) < WALK_BASE_R + HUSK_R:
                return False
        for pts, x0, x1, z0, z1 in polys:
            if x < x0 - WALK_BASE_R or x > x1 + WALK_BASE_R or z < z0 - WALK_BASE_R or z > z1 + WALK_BASE_R:
                continue
            if _point_in_poly(x, z, pts):
                return False
            if any(_seg_dist(x, z, pts[i], pts[(i + 1) % len(pts)]) < WALK_BASE_R for i in range(len(pts))):
                return False
        return True

    pos = {(i, j): (-HALF + i * WALK_GRID, -HALF + j * WALK_GRID) for i in range(n) for j in range(n)}
    ok = {k for k, (x, z) in pos.items() if legal(x, z)}
    fields = {}
    for c, (cx, cz) in CORNERS.items():
        dist: dict = {}
        heap: list = []
        for k in ok:
            x, z = pos[k]
            if math.hypot(x - cx, z - cz) <= ZONE_R + 1e-9:
                dist[k] = 0.0
                heap.append((0.0, k))
        heapq.heapify(heap)
        while heap:
            d, k = heapq.heappop(heap)
            if d > dist[k]:
                continue
            for dx, dz in _MOVES:
                j = (k[0] + dx, k[1] + dz)
                if j not in ok:
                    continue
                if abs(dx) == 2 or abs(dz) == 2:  # a knight move: its middle must be clear too
                    mx, mz = (pos[k][0] + pos[j][0]) / 2, (pos[k][1] + pos[j][1]) / 2
                    if not legal(mx, mz):
                        continue
                elif dx and dz and ((k[0] + dx, k[1]) not in ok or (k[0], k[1] + dz) not in ok):
                    continue  # a diagonal step may not cut a corner
                nd = d + WALK_GRID * math.hypot(dx, dz)
                if nd < dist.get(j, math.inf) - 1e-12:
                    dist[j] = nd
                    heapq.heappush(heap, (nd, j))
        fields[c] = dist
    return fields, pos


def husk_measurements(terrain: list[dict], husks: list[dict]) -> dict:
    """Per husk label, from each corner "1".."4": the straight line from the corner point to the husk's centre,
    and the shortest walk (walk_fields) from the edge of that corner's zone until the base touches the husk
    (None = no path). Raw inches, no comparison between corners."""
    fields, pos = walk_fields(terrain, husks)
    touch = WALK_BASE_R + HUSK_R
    out = {}
    for h in husks:
        hx, hz = _num(h.get("x")), _num(h.get("z"))
        if hx is None or hz is None:
            continue
        straight = {str(c): _r1(math.hypot(cx - hx, cz - hz)) for c, (cx, cz) in CORNERS.items()}
        walk = {}
        for c, dist in fields.items():
            best = None
            for k, d in dist.items():
                x, z = pos[k]
                gap = math.hypot(x - hx, z - hz) - touch
                if gap <= 2 * WALK_GRID:  # the last stretch straight in from a cell beside the husk
                    v = d + max(0.0, gap)
                    best = v if best is None else min(best, v)
            walk[str(c)] = _r1(best)
        out[h.get("label") or "?"] = {"straight_from_corner": straight, "walk_from_zone_edge": walk}
    return out


def build_dossier(row: dict, game_id: str, blind: bool) -> dict:
    """One game's dossier, seats named by colour (Red = player1, Blue = player2)."""
    su = _dict(row.get("setup"))
    a_seat = row.get("a_seat")
    seats = {}
    for seat, col in SEAT_COLOR.items():
        side = "A" if seat == a_seat else "B"
        info = {"seat": seat, "seeker": _dict(row.get("p1" if seat == "player1" else "p2")).get("seeker")}
        if not blind:
            info["side"] = side
            info["level"] = _dict(row.get("p1" if seat == "player1" else "p2")).get("level")
            info["flags"] = _dict(_dict(row.get("seat_flags")).get(seat))
            info["target_corner"] = target_corner(su, seat)
        seats[col] = info
    terrain = []
    abilities = {}
    for t in _list(su.get("terrain")):
        skills = [s for s in _list(t.get("skills")) if isinstance(s, str)]
        for s in skills:
            abilities.setdefault(s, skill_text(s))
        fl = _dict(t.get("flags"))
        terrain.append(
            {
                "order": t.get("order"),
                "name": t.get("name"),
                "set_of": color_of(t.get("owner")),
                "placed_by": color_of(t.get("placed_by")),
                "x": t.get("x"),
                "z": t.get("z"),
                "rotation_y": t.get("rotation_y"),
                "bounds": t.get("bounds"),
                "abilities": skills,
                "has_tall_region": bool(fl.get("tall")),
                "has_short_region": bool(fl.get("short")),
                "polygons": _list(t.get("polygons")),
                "regions": _list(t.get("regions")),
            }
        )
    husks = [
        {"label": h.get("label"), "x": h.get("x"), "z": h.get("z"), "placed_by": color_of(h.get("placed_by"))}
        for h in _list(su.get("husks"))
    ]
    bid = _dict(su.get("bid"))
    zones = _dict(su.get("zones"))
    out = {
        "id": game_id,
        "board": {
            "inches": [30, 30],
            "x": [-HALF, HALF],
            "z": [-HALF, HALF],
            "corners": {str(c): list(xz) for c, xz in CORNERS.items()},
            "opposite": {str(c): o for c, o in OPPOSITE.items()},
            "zone_radius": ZONE_R,
            "husk_base_radius": HUSK_R,
            "husk_claim_range": CLAIM_R,
            "note": "x to the right, z up; corner c's deployment zone is the 6-inch quarter circle at it. Every "
            "per-corner field is an object keyed by the corner number '1'..'4' (null: none).",
        },
        "seats": seats,
        "terrain_first": color_of(su.get("terrain_first")),
        "husk_first": color_of(su.get("husk_first")),
        "terrain": terrain,
        "terrain_abilities": abilities,
        "husks": husks,
        "husk_distances": husk_measurements(terrain, husks),
        "husk_distances_note": "per husk, from each corner: straight_from_corner = straight line from the corner "
        "point to the husk's centre; walk_from_zone_edge = the shortest walk for a base of radius "
        f"{WALK_BASE_R} inches, starting anywhere inside that corner's 6-inch zone, around every tall and short "
        "region, the board edge and the other husks, until the base touches the husk (null: no path). Measured "
        f"on a {WALK_GRID}-inch grid, so within about half an inch plus 3 percent. Inches. No units are down.",
        "bid": {
            "Red": _dict(bid.get("player1")),
            "Blue": _dict(bid.get("player2")),
            "tie": bool(bid.get("tie")),
            "winner": color_of(bid.get("winner")),
            "hands": {color_of(k): _list(v) for k, v in _dict(bid.get("hands")).items() if color_of(k)},
        },
        "reward": su.get("reward"),
        "corner_chosen_by": color_of(su.get("chooser")),
        "corners_taken": {color_of(k): v for k, v in zones.items() if color_of(k)},
        "initiative_round_1": color_of(su.get("initiative")),
    }
    gaps = setup_gaps(su)
    if gaps:
        out["setup_incomplete"] = gaps
    if not blind:
        race = _list(su.get("race"))
        out["husk_race"] = {
            str(c): race[c - 1] for c in range(1, 5) if len(race) >= c and isinstance(race[c - 1], dict)
        }
        when, snap = eval_snapshot(su)
        if snap:
            out["setup_eval"] = {
                "when": when,
                **{k: v for k, v in _dict(su.get("eval")).items() if k in ("after_husks", "bid")},
            }
        out["run_game"] = {"n": row.get("n"), "pair": row.get("pair"), "seed": row.get("seed")}
        out["result"] = {
            "outcome": row.get("outcome"),
            "winner": color_of(row.get("winner")),
            "reason": row.get("reason"),
            "round": row.get("round"),
            "mastery": {color_of(k): v for k, v in _dict(row.get("mastery")).items() if color_of(k)},
        }
    return out


# ---------------------------------------------------------------------------
# The PNG.
# ---------------------------------------------------------------------------


def _font(size: int, bold: bool = False):
    from PIL import ImageFont

    names = ["arialbd.ttf", "DejaVuSans-Bold.ttf"] if bold else ["arial.ttf", "DejaVuSans.ttf"]
    for n in names:
        try:
            return ImageFont.truetype(n, size)
        except OSError:
            continue
    try:
        return ImageFont.load_default(size=size)
    except TypeError:  # Pillow < 10.1
        return ImageFont.load_default()


def to_px(x: float, z: float) -> tuple[float, float]:
    """Board inches -> image pixels: x right, z up."""
    return (MARGIN + (x + HALF) * PX, MARGIN + (HALF - z) * PX)


def _poly_px(poly) -> list[tuple[float, float]]:
    return [to_px(v[0], v[1]) for v in poly if isinstance(v, list) and len(v) >= 2 and None not in v[:2]]


def _centroid(pts: list[tuple[float, float]]) -> tuple[float, float]:
    if not pts:
        return (0.0, 0.0)
    return (sum(p[0] for p in pts) / len(pts), sum(p[1] for p in pts) / len(pts))


LEGEND = (
    "Key: fill = terrain set; dark = tall region (blocks line of sight and line of effect), white = short region; "
    "outline and label colour = the seat that placed the piece (its number = placement order). Husk letters A-D in "
    "placement order, the small dot = the seat that placed it, the ring = 1-inch claim range. Shaded quarter "
    "circle = the corner a seat deployed in."
)


def _wrap(text: str, fits) -> list[str]:
    """Greedy word wrap; fits(line) says whether a line fits."""
    lines, cur = [], ""
    for word in text.split(" "):
        cand = f"{cur} {word}" if cur else word
        if cur and not fits(cand):
            lines.append(cur)
            cur = word
        else:
            cur = cand
    if cur:
        lines.append(cur)
    return lines


def _fmt_d(x) -> str:
    return "-" if x is None else f"{x:.1f}"


def caption_lines(d: dict) -> list[str]:
    s = d["seats"]
    lines = []
    seat_txt = []
    for col in ("Red", "Blue"):
        i = s.get(col, {})
        extra = ""
        if "side" in i:
            extra = f" (side {i['side']}, {i.get('level')}, flags {i.get('flags') or '{}'})"
        seat_txt.append(f"{col}: {i.get('seeker')}{extra}")
    lines.append(f"{d['id']}   " + "   vs   ".join(seat_txt))
    lines.append(f"Terrain placed first by {d.get('terrain_first')}; first husk placed by {d.get('husk_first')}.")
    b = d["bid"]
    if b.get("winner"):
        tie = " (tie: roll-off)" if b.get("tie") else ""
        took = {"deployment_zone": "the corner choice", "initiative": "initiative"}.get(d.get("reward"), "?")
        lines.append(
            f"Setup bid: Red {b['Red'].get('card')} (cost {b['Red'].get('cost')}), Blue {b['Blue'].get('card')} "
            f"(cost {b['Blue'].get('cost')}) -> {b.get('winner')} wins{tie}, takes {took}."
        )
    else:
        lines.append("Setup bid: NOT REACHED (the game ended before the setup bid was resolved).")
    ct = d.get("corners_taken") or {}
    if ct:
        lines.append(
            f"{d.get('corner_chosen_by')} picked the corner: Red deploys in corner {ct.get('Red')}, Blue in corner "
            f"{ct.get('Blue')}; round-1 initiative: {d.get('initiative_round_1')}."
        )
    else:
        lines.append("Corners: NOT TAKEN (the game ended before the corner pick).")
    if d.get("setup_incomplete"):
        lines.append("INCOMPLETE SETUP: missing " + "; ".join(d["setup_incomplete"]) + ".")
    hd = d.get("husk_distances") or {}
    if hd:
        lines.append(
            "Husk distances in inches from corners 1 / 2 / 3 / 4 (straight from the corner point; walk from "
            "the zone edge around obstacles, '-' = no path):"
        )
        for lab, m in hd.items():
            st = " / ".join(_fmt_d(m["straight_from_corner"].get(str(c))) for c in range(1, 5))
            wk = " / ".join(_fmt_d(m["walk_from_zone_edge"].get(str(c))) for c in range(1, 5))
            lines.append(f"   {lab}: straight {st};   walk {wk}")
    # The owner's view only (absent from a blind dossier).
    hr = d.get("husk_race") or {}
    if hr:
        lines.append(
            "Husk race (mean inches nearer than the opposite corner; husks nearer): "
            + "   ".join(
                f"c{c} {hr[str(c)].get('margin', 0):+.1f} ({hr[str(c)].get('nearer')})"
                for c in range(1, 5)
                if str(c) in hr
            )
        )
    se = _dict(d.get("setup_eval"))
    when = se.get("when")
    corners = per_corner(_dict(se.get(when)).get("corners")) if when else {}
    vals = [
        f"c{c} {row['value']:+.1f}"
        for c, row in ((c, corners.get(str(c))) for c in range(1, 5))
        if isinstance(row, dict) and isinstance(row.get("value"), int | float)
    ]
    if vals:
        label = "at the bid" if when == "bid" else "after the husks; no bid snapshot"
        lines.append(f"SetupEval corner values ({label}): " + "   ".join(vals))
    if any(i.get("target_corner") for i in s.values()):
        lines.append(
            "Target corners (dashed ring 'T'): "
            + ", ".join(
                f"{col} {s[col].get('target_corner')}" for col in ("Red", "Blue") if s[col].get("target_corner")
            )
        )
    r = d.get("result")
    if r:
        lines.append(f"Result: {r.get('outcome')} {r.get('winner') or ''} ({r.get('reason')}, round {r.get('round')})")
    return lines


def render_png(d: dict, path: Path) -> None:
    from PIL import Image, ImageDraw

    f_cap = _font(15)
    probe = ImageDraw.Draw(Image.new("RGB", (8, 8)))
    cap = []
    for line in [*caption_lines(d), LEGEND]:
        cap.extend(_wrap(line, lambda s: probe.textlength(s, font=f_cap) <= WIDTH - 2 * MARGIN))
    cap_h = 24 * len(cap) + 30
    img = Image.new("RGBA", (WIDTH, WIDTH + cap_h), (255, 255, 255, 255))
    draw = ImageDraw.Draw(img)
    f_small, f_mid, f_big = _font(13), _font(16, True), _font(30, True)
    # Board and grid (1", every 5" darker, labelled).
    draw.rectangle([MARGIN, MARGIN, MARGIN + BOARD_PX, MARGIN + BOARD_PX], fill=RGB["board"])
    for i in range(31):
        v = -HALF + i
        col = RGB["grid5"] if i % 5 == 0 else RGB["grid"]
        x0, _ = to_px(v, 0)
        _, z0 = to_px(0, v)
        draw.line([x0, MARGIN, x0, MARGIN + BOARD_PX], fill=col, width=1)
        draw.line([MARGIN, z0, MARGIN + BOARD_PX, z0], fill=col, width=1)
        if i % 5 == 0:
            draw.text((x0 - 8, MARGIN + BOARD_PX + 6), f"{int(v)}", fill=RGB["ink"], font=f_small)
            draw.text((MARGIN - 34, z0 - 7), f"{int(v)}", fill=RGB["ink"], font=f_small)
    draw.text((MARGIN + BOARD_PX - 30, MARGIN + BOARD_PX + 24), "x ->", fill=RGB["ink"], font=f_small)
    draw.text((8, MARGIN - 40), "z ^", fill=RGB["ink"], font=f_small)

    overlay = Image.new("RGBA", img.size, (0, 0, 0, 0))
    od = ImageDraw.Draw(overlay)
    # Deployment zones: the corner each seat deployed in, filled in its colour.
    taken = {v: k for k, v in (d.get("corners_taken") or {}).items() if v}
    for c, (cx, cz) in CORNERS.items():
        px, pz = to_px(cx, cz)
        r = ZONE_R * PX
        # PIL angles: 0 = +x, clockwise (image y down). Quarter facing the board centre.
        start = {1: 90, 2: 0, 3: 180, 4: 270}[c]
        seat_col = taken.get(c)
        fill = (*RGB[seat_col], 70) if seat_col else (160, 160, 160, 40)
        od.pieslice([px - r, pz - r, px + r, pz + r], start, start + 90, fill=fill)
        od.arc([px - r, pz - r, px + r, pz + r], start, start + 90, fill=(*RGB["zone"], 255), width=2)
    # Terrain footprints (fill by set), regions on top (tall dark, short light), outline in the placer's colour.
    names = sorted({t.get("name") or "?" for t in d["terrain"]})
    fill_of = {n: PALETTE[i % len(PALETTE)] for i, n in enumerate(names)}
    for t in d["terrain"]:
        base = fill_of[t.get("name") or "?"]
        for poly in _list(t.get("polygons")):
            pts = _poly_px(poly)
            if len(pts) >= 3:
                od.polygon(pts, fill=(*base, 150))
        for rg in _list(t.get("regions")):
            pts = _poly_px(_list(_dict(rg).get("polygon")))
            if len(pts) >= 3:
                tall = _dict(rg).get("kind") == "tall"
                od.polygon(pts, fill=(40, 40, 40, 170) if tall else (255, 255, 255, 120))
    img = Image.alpha_composite(img, overlay)
    draw = ImageDraw.Draw(img)
    for t in d["terrain"]:
        line = RGB.get(t.get("placed_by") or "", RGB["ink"])
        allpts = []
        for poly in _list(t.get("polygons")):
            pts = _poly_px(poly)
            if len(pts) >= 3:
                draw.line([*pts, pts[0]], fill=line, width=3)
                allpts.extend(pts)
        kinds = "/".join(
            k for k, on in (("tall", t.get("has_tall_region")), ("short", t.get("has_short_region"))) if on
        )
        label = f"{t.get('order') or '?'}. {t.get('name')}"
        sub = (kinds or "flat") + "".join(f" - {s}" for s in _list(t.get("abilities")))
        cx, cz = to_px(t["x"], t["z"]) if t.get("x") is not None else _centroid(allpts)
        for i, txt in enumerate((label, sub)):
            w = draw.textlength(txt, font=f_small)
            y = cz - 16 + i * 15
            draw.rectangle([cx - w / 2 - 2, y - 1, cx + w / 2 + 2, y + 14], fill=(255, 255, 255, 220))
            draw.text((cx - w / 2, y), txt, fill=line, font=f_small)
    # Husks: base, 1" claim ring, letter, placer dot.
    for h in d["husks"]:
        if h.get("x") is None:
            continue
        px, pz = to_px(h["x"], h["z"])
        rr = (HUSK_R + CLAIM_R) * PX
        draw.ellipse([px - rr, pz - rr, px + rr, pz + rr], outline=RGB["husk"], width=2)
        r = max(HUSK_R * PX, 11)
        draw.ellipse([px - r, pz - r, px + r, pz + r], fill=RGB["husk"])
        lab = h.get("label") or "?"
        w = draw.textlength(lab, font=f_mid)
        draw.text((px - w / 2, pz - 9), lab, fill=(255, 255, 255), font=f_mid)
        pc = RGB.get(h.get("placed_by") or "")
        if pc:
            draw.ellipse([px + r - 2, pz - r - 6, px + r + 8, pz - r + 4], fill=pc)
    # Corner labels, the seat that took each corner, and (owner's view only) target markers.
    targets = {col: i.get("target_corner") for col, i in d["seats"].items() if i.get("target_corner")}
    for c, (cx, cz) in CORNERS.items():
        px, pz = to_px(cx, cz)
        dx = -1 if cx > 0 else 1
        dz = -1 if pz < WIDTH / 2 else 1
        lx, lz = px + dx * 2.2 * PX, pz - dz * 2.2 * PX
        draw.text((lx - 9, lz - 18), str(c), fill=RGB["ink"], font=f_big)
        seat_col = taken.get(c)
        if seat_col:
            # under the corner number (above it on the bottom row), inside the zone
            txt = f"{seat_col} deploys"
            w = draw.textlength(txt, font=f_mid)
            ty = lz + 22 if dz < 0 else lz - 40
            draw.text((lx + 6 - w / 2, ty), txt, fill=RGB[seat_col], font=f_mid)
        for k, (col, tc) in enumerate(sorted(targets.items())):
            if tc == c:
                rr = (ZONE_R + 0.6 + 0.6 * k) * PX
                start = {1: 90, 2: 0, 3: 180, 4: 270}[c]
                for a in range(start, start + 90, 8):
                    draw.arc([px - rr, pz - rr, px + rr, pz + rr], a, a + 4, fill=RGB[col], width=4)
                mx = px + dx * (rr / math.sqrt(2)) - 8
                mz = pz - dz * (rr / math.sqrt(2)) - 10
                draw.text((mx, mz), "T", fill=RGB[col], font=f_mid)
    # Caption.
    y = WIDTH + 6
    for line in cap:
        draw.text((MARGIN, y), line, fill=RGB["ink"], font=f_cap)
        y += 24
    img.convert("RGB").save(path)


# ---------------------------------------------------------------------------
# Main.
# ---------------------------------------------------------------------------


def load_rows(run_dir: Path) -> tuple[list[dict], list[dict]]:
    """(kept, dropped): the rows whose setup probe completed, and the ones dropped (placement never finished)."""
    rows = []
    with open(run_dir / "games.jsonl", encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if line:
                rows.append(json.loads(line))
    kept = [r for r in rows if _dict(r.get("setup")).get("complete")]
    dropped = [r for r in rows if not _dict(r.get("setup")).get("complete")]
    return kept, dropped


def default_pool(run_dirs: list[Path], seed: int) -> str:
    """A short tag for a judging pool: a hash of the runs' names and the seed (says nothing about the runs)."""
    h = hashlib.sha1(("|".join(sorted(p.resolve().name for p in run_dirs)) + f"#{seed}").encode("utf-8"))
    return "P" + h.hexdigest()[:5]


def key_entry(run_dir: Path, r: dict) -> dict:
    a_seat = r.get("a_seat")
    return {
        "run": run_dir.name,
        "n": r.get("n"),
        "pair": r.get("pair"),
        "a_seat": a_seat,
        "a_color": color_of(a_seat),
        "b_color": color_of("player2" if a_seat == "player1" else "player1"),
        "seat_flags": {color_of(k): v for k, v in _dict(r.get("seat_flags")).items() if color_of(k)},
        "a_flags": r.get("a_flags"),
        "b_flags": r.get("b_flags"),
        "setup_incomplete": setup_gaps(_dict(r.get("setup"))) or None,
    }


def write_dossiers(
    run_dirs: list[Path] | Path,
    games: int | None,
    blind: bool,
    seed: int,
    out: Path | None = None,
    key_path: Path | None = None,
    pool: str | None = None,
    force: bool = False,
) -> dict:
    """Write the dossiers; return {written: [png paths], out, key, report}."""
    if isinstance(run_dirs, Path):
        run_dirs = [run_dirs]
    if len(run_dirs) > 1 and out is None:
        raise SystemExit("more than one run: name the output folder with --out")
    pooled: list[tuple[Path, dict]] = []
    report = {"runs": {}}
    for rd in run_dirs:
        kept, dropped = load_rows(rd)
        pooled.extend((rd, r) for r in kept)
        report["runs"][rd.name] = {
            "games": len(kept) + len(dropped),
            "kept": len(kept),
            "kept_incomplete": [r.get("n") for r in kept if setup_gaps(_dict(r.get("setup")))],
            # a dropped game loses one setup of EACH side (every game has an A seat and a B seat)
            "dropped": [{"n": r.get("n"), "outcome": r.get("outcome")} for r in dropped],
        }
    if not pooled:
        raise SystemExit(f"no game with a complete setup probe in {[str(p / 'games.jsonl') for p in run_dirs]}")
    if blind:
        out = out or (run_dirs[0] / "dossier_blind")
        key_path = key_path or out.parent / f"{out.name}_key.json"
        if out.resolve() in key_path.resolve().parents:
            raise SystemExit(f"the key {key_path} must not be inside the blind folder {out}")
        pool = pool or default_pool(run_dirs, seed)
        if not re.match(r"^[A-Za-z0-9]+$", pool):
            raise SystemExit(f"--pool {pool!r}: letters and digits only")
        if out.exists() and any(out.iterdir()):
            if not force:
                raise SystemExit(f"{out} is not empty; pass --force to replace its dossiers")
            for p in out.iterdir():
                if p.is_file() and (BLIND_FILE.match(p.name) or p.name == "_key.json"):
                    p.unlink()
            left = [p.name for p in out.iterdir()]
            if left:
                raise SystemExit(f"{out} holds files that are not blind dossiers: {left[:5]}")
        random.Random(seed).shuffle(pooled)
    else:
        out = out or (run_dirs[0] / "dossier")
    out.mkdir(parents=True, exist_ok=True)
    if games:
        pooled = pooled[:games]
    key = {}
    written = []
    for i, (rd, r) in enumerate(pooled, 1):
        gid = f"{pool}-{i:02d}" if blind else f"game_{r.get('n')}"
        stem = gid if blind else (f"game_{r.get('n')}" if len(run_dirs) == 1 else f"{rd.name}_game_{r.get('n')}")
        d = build_dossier(r, gid, blind)
        with open(out / f"{stem}.json", "w", encoding="utf-8") as f:
            json.dump(d, f, indent=1, sort_keys=True)
        render_png(d, out / f"{stem}.png")
        written.append(out / f"{stem}.png")
        if blind:
            key[gid] = key_entry(rd, r)
    if blind:
        key_path.parent.mkdir(parents=True, exist_ok=True)
        with open(key_path, "w", encoding="utf-8") as f:
            json.dump({"pool": pool, "seed": seed, "games": key, "report": report}, f, indent=1, sort_keys=True)
    return {"written": written, "out": out, "key": key_path if blind else None, "report": report}


def print_report(res: dict) -> None:
    print(f"{len(res['written'])} dossiers -> {res['out']}")
    if res["key"]:
        print(f"key (keep it from the judge) -> {res['key']}")
    for run, x in res["report"]["runs"].items():
        drop = x["dropped"]
        print(
            f"  {run}: {x['games']} games, {x['kept']} with a setup probe; dropped {len(drop)} "
            f"(= {len(drop)} setups of side A and {len(drop)} of side B; placement never finished)"
            + (f": {drop[:8]}" if drop else "")
            + (f"; kept but incomplete (marked): games {x['kept_incomplete']}" if x["kept_incomplete"] else "")
        )


def _selftest_row() -> dict:
    return {
        "n": 3,
        "pair": 1,
        "seed": 9,
        "a_seat": "player2",
        "p1": {"seeker": "sigrith", "level": "hard"},
        "p2": {"seeker": "auric", "level": "hard"},
        "seat_flags": {"player1": [], "player2": {"setup_v2": True}},
        "outcome": "win",
        "winner": "player2",
        "setup": {
            "complete": True,
            "terrain_first": "player2",
            "husk_first": "player1",
            "terrain": [
                {
                    "order": 1,
                    "name": "Noxious Fleshgardens",
                    "owner": "player2",
                    "placed_by": "player2",
                    "x": 0,
                    "z": 0,
                    "polygons": [[[-3, -2], [3, -2], [3, 2], [-3, 2]]],
                    "regions": [{"kind": "tall", "polygon": [[-1, -1], [1, -1], [1, 1], [-1, 1]]}],
                    "skills": ["Hazardous 3"],
                    "flags": {"tall": True, "hazardous": True},
                }
            ],
            "husks": [{"label": "A", "x": 9, "z": -12, "placed_by": "player1"}],
            "bid": {"player1": {"card": "X", "cost": 1}, "player2": {"card": "Y", "cost": 3}, "winner": "player2"},
            "reward": "deployment_zone",
            "chooser": "player2",
            "zones": {"player1": 4, "player2": 1},
            "race": [{"margin": 1, "nearer": 1}, {"margin": 0, "nearer": 0}, {"margin": 0, "nearer": 0}, {}],
            "targets": {"bid": {"player2": {"corner": 1}, "player1": []}},
            # the bid snapshot's per-corner arrays arrive with holes (objects keyed "1", "4"; owner's view only)
            "eval": {
                "after_husks": {"corners": [{"value": 2.5}, {"value": 0}, {"value": 0}, {"value": -2.5}]},
                "bid": {
                    "corners": {"1": {"value": 2.5, "terms": {"race": 1}}, "4": {"value": -2.5}},
                    "husks": [{"pos": {"x": 9, "z": -12}, "dist": {"1": 22.07, "3": 0.25, "4": 27.73}, "race": []}],
                },
            },
        },
    }


def selftest() -> int:
    """Synthetic rows through build_dossier (blind and not), render_png and write_dossiers."""
    row = _selftest_row()
    assert per_corner([1, 2, 3, 4]) == {"1": 1, "2": 2, "3": 3, "4": 4}
    assert per_corner({"2": 5, "4": 6}) == {"1": None, "2": 5, "3": None, "4": 6}
    assert skill_text("Hazardous 3") and "3 damage" in skill_text("Hazardous 3"), skill_text("Hazardous 3")
    open_d = build_dossier(row, "game_3", blind=False)
    assert open_d["seats"]["Blue"]["flags"] == {"setup_v2": True} and open_d["seats"]["Red"]["flags"] == {}
    assert open_d["seats"]["Blue"]["target_corner"] == 1 and open_d["corners_taken"] == {"Red": 4, "Blue": 1}
    cap = caption_lines(open_d)
    assert any("SetupEval corner values (at the bid)" in s for s in cap), cap
    blind_d = build_dossier(row, "P1-01", blind=True)
    text = json.dumps(blind_d)
    for leak in (
        "setup_v2",
        '"side"',
        "side A",
        "side B",
        "target",
        "result",
        "seed",
        '"level"',
        "setup_eval",
        "value",
        "terms",
        "husk_race",
        "race",
        "margin",
        "nearer",
        "hold",
        "flags",
    ):
        assert leak not in text, f"blind dossier leaks {leak}"
    capb = " ".join(caption_lines(blind_d))
    for leak in ("SetupEval", "Husk race", "Target", "Result", "side ", "flags"):
        assert leak not in capb, f"blind caption leaks {leak}"
    hd = blind_d["husk_distances"]["A"]
    st, wk = hd["straight_from_corner"], hd["walk_from_zone_edge"]
    assert st["3"] == round(math.hypot(6, 3), 1), hd
    assert wk["3"] <= WALK_GRID, hd  # the zone of corner 3 reaches within touching distance of A (6.7 - 6 < 1.6)
    for c in "124":  # open board: the walk is the straight line less the zone and the touch, within the grid
        assert st[c] - ZONE_R - 1.6 - 0.1 <= wk[c] <= (st[c] - ZONE_R - 1.6) * 1.06 + 0.6, (c, hd)
    # a tall wall closing corner 2 off: no path (null), the others unchanged; the bot's evaluator is not read
    wall = [
        {"kind": "tall", "polygon": [[-15, 7], [-7, 7], [-7, 8], [-15, 8]]},
        {"kind": "tall", "polygon": [[-8, 7], [-7, 7], [-7, 15], [-8, 15]]},
    ]
    walled = [*row["setup"]["terrain"], {"name": "Wall", "x": -8, "z": 8, "polygons": [], "regions": wall}]
    wd = build_dossier({**row, "setup": {**row["setup"], "terrain": walled, "eval": {}}}, "P1-03", blind=True)
    w2 = wd["husk_distances"]["A"]["walk_from_zone_edge"]
    assert w2["2"] is None and {c: w2[c] for c in "134"} == {c: wk[c] for c in "134"}, (w2, wk)
    assert blind_d["terrain_abilities"]["Hazardous 3"], blind_d["terrain_abilities"]
    # after_husks only: the caption says so
    only_after = {**row, "setup": {**row["setup"], "eval": {"after_husks": row["setup"]["eval"]["after_husks"]}}}
    assert any("after the husks" in s for s in caption_lines(build_dossier(only_after, "g", blind=False)))
    # a game that ended before the bid: marked, no invented winner
    early = {**row, "n": 6, "setup": {**row["setup"], "bid": {"hands": {}}, "zones": {}, "reward": None}}
    ed = build_dossier(early, "P1-02", blind=True)
    assert ed["setup_incomplete"] and ed["bid"]["winner"] is None, ed
    ce = " ".join(caption_lines(ed))
    assert "NOT REACHED" in ce and "None wins" not in ce and "INCOMPLETE" in ce, ce
    with tempfile.TemporaryDirectory() as td:
        runs = []
        for name, extra in (("runA", []), ("runB", [early])):
            run = Path(td) / name
            run.mkdir()
            rows = [row, {**row, "n": 4, "a_seat": "player1"}, {"n": 5, "outcome": "error", "setup": {}}, *extra]
            (run / "games.jsonl").write_text("\n".join(json.dumps(r) for r in rows) + "\n", encoding="utf-8")
            runs.append(run)
        out = Path(td) / "pool"
        res = write_dossiers(runs, None, blind=True, seed=1, out=out)
        assert len(res["written"]) == 5 and all(p.stat().st_size > 10000 for p in res["written"]), res["written"]
        files = sorted(p.name for p in out.iterdir())
        assert all(BLIND_FILE.match(n) for n in files) and len(files) == 10, files
        key = json.loads(res["key"].read_text(encoding="utf-8"))
        assert res["key"].parent == out.parent and res["key"].name == "pool_key.json", res["key"]
        ids = sorted(key["games"])
        assert len(set(ids)) == 5 and all(i.startswith(key["pool"] + "-") for i in ids), ids
        assert {(k["run"], k["n"]) for k in key["games"].values()} == {
            ("runA", 3),
            ("runA", 4),
            ("runB", 3),
            ("runB", 4),
            ("runB", 6),
        }
        assert key["report"]["runs"]["runA"]["dropped"] == [{"n": 5, "outcome": "error"}]
        assert key["report"]["runs"]["runB"]["kept_incomplete"] == [6]
        # a second pool from other seeds gets other ids; a non-empty folder needs --force
        assert default_pool(runs, 2) != key["pool"]
        try:
            write_dossiers(runs, None, blind=True, seed=1, out=out)
            raise AssertionError("wrote into a non-empty blind folder")
        except SystemExit:
            pass
        write_dossiers(runs, 2, blind=True, seed=1, out=out, force=True)
        assert len(list(out.iterdir())) == 4
        try:
            write_dossiers(runs, None, blind=True, seed=1, out=out, key_path=out / "k.json", force=True)
            raise AssertionError("key inside the blind folder")
        except SystemExit:
            pass
        res = write_dossiers(runs[0], None, blind=False, seed=1)
        assert len(res["written"]) == 2 and res["key"] is None
    print("setup_dossier selftest OK")
    return 0


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("run_dirs", nargs="*", type=Path, help="bot_match run directories (each holds games.jsonl)")
    ap.add_argument("--games", type=int, default=None, help="dossiers for this many games of the pool (default: all)")
    ap.add_argument("--blind", action="store_true", help="the judge's view: neutral facts only, shuffled, key apart")
    ap.add_argument("--seed", type=int, default=1, help="--blind: the shuffle's seed")
    ap.add_argument("--pool", default=None, help="--blind: the id prefix (default: a hash of the runs and seed)")
    ap.add_argument("--out", type=Path, default=None, help="output dir (default: <run_dir>/dossier[_blind])")
    ap.add_argument("--key", type=Path, default=None, help="--blind: the key file (default: <out>_key.json)")
    ap.add_argument("--force", action="store_true", help="--blind: replace the dossiers in a non-empty --out")
    ap.add_argument("--selftest", action="store_true")
    args = ap.parse_args(argv)
    try:
        import PIL  # noqa: F401
    except ImportError:
        raise SystemExit("needs Pillow: pip install pillow") from None
    if args.selftest:
        return selftest()
    if not args.run_dirs:
        ap.error("a run_dir is required")
    res = write_dossiers(args.run_dirs, args.games, args.blind, args.seed, args.out, args.key, args.pool, args.force)
    print_report(res)
    return 0


if __name__ == "__main__":
    sys.exit(main())
