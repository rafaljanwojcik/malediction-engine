"""
Streamlit UI for authoring obstacle-region polygons on terrain card textures.

Polygons are stored normalized to image space [0..1], origin top-left, x=right,
y=down. Each region has a `kind` (currently "tall" or "short"). Output is
merged in-place into data/card_database.json under each terrain card's
`texture_variants` array — keyed by `texture_url`.

Inputs:
    data/card_database.json    (existing terrain cards, mutated in place)
    data/terrain_textures.json (built by scripts/extract_terrain_textures.py)

Run:
    py -m streamlit run scripts/terrain_region_editor.py
"""

from __future__ import annotations

import json
import os

import streamlit as st
from PIL import Image

# Compatibility shim: streamlit-drawable-canvas 0.9.x calls
# `streamlit.elements.image.image_to_url(image, width:int, clamp, channels,
# format, image_id)`. Streamlit 1.40+ moved this function and changed its
# signature: width is now a `LayoutConfig` instance, not a raw int. Wrap the
# new function so the canvas component's old call shape still works.
try:
    import streamlit.elements.image as _st_image_mod  # type: ignore[attr-defined]

    if not hasattr(_st_image_mod, "image_to_url"):
        from streamlit.elements.lib.image_utils import (
            image_to_url as _new_image_to_url,
        )
        from streamlit.elements.lib.layout_utils import LayoutConfig as _LayoutConfig

        def _image_to_url_compat(image, width, clamp, channels, output_format, image_id):
            return _new_image_to_url(
                image,
                _LayoutConfig(width=width if isinstance(width, int) else None),
                clamp,
                channels,
                output_format,
                image_id,
            )

        _st_image_mod.image_to_url = _image_to_url_compat  # type: ignore[attr-defined]
except Exception:  # pragma: no cover — only relevant at import time
    pass

from streamlit_drawable_canvas import st_canvas  # noqa: E402

BASE_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DB_PATH = os.path.join(BASE_DIR, "data", "card_database.json")
TEXTURES_PATH = os.path.join(BASE_DIR, "data", "terrain_textures.json")

# Visual styling per region kind. RGB (no alpha) — alpha is appended per-use.
KIND_COLORS = {
    "tall": (220, 40, 40),  # red
    "short": (240, 200, 30),  # yellow
}
KIND_ORDER = ["tall", "short"]

# Max canvas width to keep the UI responsive — texture is scaled down to fit.
MAX_CANVAS_WIDTH = 900


# ---------- IO helpers ---------------------------------------------------------


def _tts_images_dir():
    """Tabletop Simulator's image cache: TTS_DATA_DIR, else this checkout when it sits in the game's data
    folder, else the default data folder under Documents."""
    env = os.environ.get("TTS_DATA_DIR")
    here = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    default = os.path.join(os.path.expanduser("~"), "Documents", "My Games", "Tabletop Simulator")
    for base in (env, here, default):
        if base and os.path.isdir(os.path.join(base, "Mods", "Images")):
            return os.path.join(base, "Mods", "Images")
    return os.path.join(env or default, "Mods", "Images")


def load_db() -> dict:
    with open(DB_PATH, encoding="utf-8") as f:
        return json.load(f)


def save_db(db: dict) -> None:
    with open(DB_PATH, "w", encoding="utf-8") as f:
        json.dump(db, f, indent=2, ensure_ascii=False)


def load_textures() -> dict[str, list[dict]]:
    if not os.path.exists(TEXTURES_PATH):
        return {}
    with open(TEXTURES_PATH, encoding="utf-8") as f:
        return json.load(f)


# ---------- DB lookup helpers --------------------------------------------------


def find_card(db: dict, name: str) -> dict | None:
    for card in db.get("cards", []):
        if card.get("name") == name and card.get("card_type") == "terrain":
            return card
    return None


def find_or_create_variant(card: dict, texture_url: str) -> dict:
    """Return the texture_variants entry for the given URL, creating it if missing."""
    variants = card.setdefault("texture_variants", [])
    for v in variants:
        if v.get("texture_url") == texture_url:
            v.setdefault("regions", [])
            return v
    new_v = {"texture_url": texture_url, "regions": []}
    variants.append(new_v)
    return new_v


def variant_regions(card: dict | None, texture_url: str) -> list[dict]:
    if not card:
        return []
    for v in card.get("texture_variants", []) or []:
        if v.get("texture_url") == texture_url:
            return v.get("regions") or []
    return []


# ---------- Canvas <-> normalized polygon conversion --------------------------


def fabric_polygon_object(polygon_norm: list[list[float]], cw: int, ch: int, kind: str) -> dict:
    """
    Build a fabric.js polygon object dict for st_canvas `initial_drawing`.

    Use the canonical fabric layout: `points` are stored bbox-relative (0..w,
    0..h), and `left`/`top` are the world position of the bbox top-left. This
    lets fabric correctly compute `pathOffset = (w/2, h/2)` on load and keeps
    the round-trip stable when the user repositions the polygon (only
    `left`/`top` change; `points` stay put).
    """
    abs_pts = [(float(x) * cw, float(y) * ch) for (x, y) in polygon_norm]
    xs = [p[0] for p in abs_pts]
    ys = [p[1] for p in abs_pts]
    orig_min_x, orig_min_y = min(xs), min(ys)
    max_x, max_y = max(xs), max(ys)
    width = max_x - orig_min_x
    height = max_y - orig_min_y

    # Points are bbox-relative regardless of where the bbox originally
    # lived in canvas-space. The bbox top-left is then placed via
    # `left`/`top` below.
    rel_pts = [(x - orig_min_x, y - orig_min_y) for (x, y) in abs_pts]

    # Recovery for legacy corrupt saves: if the polygon's bbox is fully
    # off-canvas (norm coords > 1 or < 0 from older buggy extraction),
    # nudge it into the visible area so the user can move/resize it.
    if orig_min_x >= cw or max_x <= 0 or orig_min_y >= ch or max_y <= 0:
        min_x = max(10.0, min(cw - width - 10.0, 50.0))
        min_y = max(10.0, min(ch - height - 10.0, 50.0))
    else:
        min_x, min_y = orig_min_x, orig_min_y

    r, g, b = KIND_COLORS.get(kind, (200, 200, 200))
    fill = f"rgba({r},{g},{b},0.35)"
    stroke = f"rgba({r},{g},{b},1.0)"
    return {
        "type": "polygon",
        "version": "4.4.0",
        "originX": "left",
        "originY": "top",
        "left": min_x,
        "top": min_y,
        "width": width,
        "height": height,
        "scaleX": 1,
        "scaleY": 1,
        "angle": 0,
        "fill": fill,
        "stroke": stroke,
        "strokeWidth": 2,
        "points": [{"x": x, "y": y} for x, y in rel_pts],
        "pathOffset": {"x": width / 2, "y": height / 2},
        "kind": kind,  # custom field; fabric ignores unknowns but preserves
    }


def _path_offset(obj: dict) -> tuple[float, float]:
    """
    Recover fabric.js `pathOffset` (the points-space bbox center).
    streamlit-drawable-canvas often serializes `pathOffset` as null even
    though fabric requires it for correct rendering — fabric recomputes it
    on load from the points bbox. We do the same here.
    """
    po = obj.get("pathOffset")
    if isinstance(po, dict):
        x = po.get("x")
        y = po.get("y")
        if x is not None and y is not None:
            return float(x), float(y)

    xs: list[float] = []
    ys: list[float] = []
    otype = obj.get("type")
    if otype == "polygon":
        for pt in obj.get("points") or []:
            xs.append(float(pt["x"]))
            ys.append(float(pt["y"]))
    elif otype == "path":
        for seg in obj.get("path") or []:
            if isinstance(seg, list) and len(seg) >= 3 and seg[0] in ("M", "L"):
                xs.append(float(seg[1]))
                ys.append(float(seg[2]))
    if not xs or not ys:
        return 0.0, 0.0
    return (min(xs) + max(xs)) / 2, (min(ys) + max(ys)) / 2


def _fabric_local_to_world(obj: dict, lx: float, ly: float) -> tuple[float, float]:
    """
    Map a vertex from a fabric.js object's local (points-space) coords to
    absolute canvas-space coords.

    Fabric.js polygon/path serialization:
      * `points` / `path` coords are stored in the object's points-space.
      * `pathOffset` is the bbox-center in that space (recomputed by
        fabric on load when the JSON omits it — see `_path_offset`).
      * `left` / `top` is the world position of the object's origin pivot
        (originX/originY tell us which corner/center this is).
      * `scaleX` / `scaleY` apply uniformly to local coords; default 1.
      * `width` / `height` are bbox dimensions in points-space.

    Render formula (ignoring rotation — we don't expose rotation in the UI):
        rel = (local - pathOffset) * scale
        # offset to bbox top-left given originX/originY:
        if originX == "left":   rel.x += width  * scale.x / 2
        if originX == "right":  rel.x -= width  * scale.x / 2
        if originY == "top":    rel.y += height * scale.y / 2
        if originY == "bottom": rel.y -= height * scale.y / 2
        world = (left, top) + rel
    """
    sx = float(obj.get("scaleX", 1) or 1)
    sy = float(obj.get("scaleY", 1) or 1)
    ox = obj.get("originX", "left")
    oy = obj.get("originY", "top")
    w = float(obj.get("width", 0) or 0)
    h = float(obj.get("height", 0) or 0)
    left = float(obj.get("left", 0) or 0)
    top = float(obj.get("top", 0) or 0)
    pox, poy = _path_offset(obj)

    rel_x = (lx - pox) * sx
    rel_y = (ly - poy) * sy
    if ox == "left":
        rel_x += (w * sx) / 2
    elif ox == "right":
        rel_x -= (w * sx) / 2
    if oy == "top":
        rel_y += (h * sy) / 2
    elif oy == "bottom":
        rel_y -= (h * sy) / 2
    return left + rel_x, top + rel_y


def extract_polygon_from_fabric(obj: dict, cw: int, ch: int) -> list[list[float]] | None:
    """
    Pull a normalized polygon out of a fabric.js object emitted by st_canvas.
    streamlit-drawable-canvas emits "path" objects for polygon-mode draws.
    Reloaded polygons (from initial_drawing) come back as "polygon" type.
    Both share fabric's points-space → world-space transform via
    `_fabric_local_to_world`.
    """
    points: list[tuple[float, float]] = []
    otype = obj.get("type")

    if otype == "polygon":
        for pt in obj.get("points", []) or []:
            wx, wy = _fabric_local_to_world(obj, float(pt["x"]), float(pt["y"]))
            points.append((wx, wy))
    elif otype == "path":
        path = obj.get("path", [])
        for seg in path:
            if not isinstance(seg, list) or len(seg) < 3:
                continue
            cmd = seg[0]
            if cmd in ("M", "L"):
                wx, wy = _fabric_local_to_world(obj, float(seg[1]), float(seg[2]))
                points.append((wx, wy))
    else:
        return None

    if len(points) < 3:
        return None
    return [[round(x / cw, 5), round(y / ch, 5)] for (x, y) in points]


# ---------- UI -----------------------------------------------------------------


def render_sidebar(db: dict, textures: dict[str, list[dict]]) -> tuple[str | None, str | None]:
    st.sidebar.title("Terrain region editor")

    terrain_names = [c["name"] for c in db.get("cards", []) if c.get("card_type") == "terrain"]
    if not terrain_names:
        st.sidebar.error("No terrain cards in card_database.json")
        return None, None

    st.sidebar.subheader("Cards")
    rows: list[str] = []
    for name in terrain_names:
        card = find_card(db, name)
        variants = textures.get(name, [])
        if not variants:
            rows.append(f"- **{name}** — no variants in textures.json")
            continue
        n_authored = sum(1 for v in variants if variant_regions(card, v["texture_url"]))
        badge = "[OK]" if n_authored == len(variants) else f"[{n_authored}/{len(variants)}]"
        rows.append(f"- **{name}** {badge}")
    st.sidebar.markdown("\n".join(rows))

    st.sidebar.subheader("Select")
    selectable = [n for n in terrain_names if textures.get(n)]
    if not selectable:
        st.sidebar.warning(
            "No terrain cards have variants in terrain_textures.json. " "Run scripts/extract_terrain_textures.py first."
        )
        return None, None

    card_name = st.sidebar.selectbox("Card", selectable, key="card_select")
    card = find_card(db, card_name)
    variants = textures.get(card_name, [])

    def _label(idx: int, v: dict) -> str:
        n_regions = len(variant_regions(card, v["texture_url"]))
        marker = "+" if v.get("exists") else "?"
        return f"#{idx + 1} [{marker}] regions={n_regions} scale={v.get('scale')}"

    variant_idx = st.sidebar.selectbox(
        "Variant",
        list(range(len(variants))),
        format_func=lambda i: _label(i, variants[i]),
        key=f"variant_select_{card_name}",
    )
    return card_name, variants[variant_idx]["texture_url"]


def main() -> None:
    st.set_page_config(page_title="Terrain Region Editor", layout="wide")

    if not os.path.exists(DB_PATH):
        st.error(f"Card database not found: {DB_PATH}")
        return
    if not os.path.exists(TEXTURES_PATH):
        st.error(f"Terrain textures not found: {TEXTURES_PATH}. Run scripts/extract_terrain_textures.py first.")
        return

    db = load_db()
    textures = load_textures()

    card_name, texture_url = render_sidebar(db, textures)
    if not card_name or not texture_url:
        st.info("Pick a card and variant in the sidebar.")
        return

    # Locate variant info from terrain_textures.json
    variant_info = next(
        (v for v in textures.get(card_name, []) if v["texture_url"] == texture_url),
        None,
    )
    if not variant_info:
        st.error("Variant info missing in terrain_textures.json.")
        return

    cached_path = os.path.join(_tts_images_dir(), variant_info.get("cached_filename") or "")
    if not os.path.isfile(cached_path):
        st.error(
            f"Cached texture not on disk: {cached_path}\n\n"
            "Open the table in TTS so it caches the texture, then re-run "
            "scripts/extract_terrain_textures.py."
        )
        return

    try:
        img = Image.open(cached_path).convert("RGBA")
    except Exception as e:
        st.error(f"Could not open texture: {e}")
        return

    iw, ih = img.size
    # Scale to fit the canvas while preserving aspect ratio.
    scale = min(1.0, MAX_CANVAS_WIDTH / iw)
    cw = int(round(iw * scale))
    ch = int(round(ih * scale))

    st.title(f"{card_name}")
    st.caption(
        f"Variant URL: {texture_url}  \nImage size: {iw} x {ih} px  "
        f"| canvas: {cw} x {ch}  | TTS scale: {variant_info.get('scale')}"
    )

    # Tool mode: draw new polygons vs reposition existing ones.
    tool = st.radio(
        "Tool",
        ["draw", "move/resize"],
        horizontal=True,
        key="tool_mode",
        help=(
            "draw: click to add vertices, double-click to close a new polygon. "
            "move/resize: drag existing polygons or their corner handles; no new "
            "polygons are created in this mode."
        ),
    )
    drawing_mode = "transform" if tool == "move/resize" else "polygon"

    # Active region kind toggle (only relevant in draw mode)
    kind = st.radio(
        "Active polygon kind",
        KIND_ORDER,
        format_func=lambda k: f"{k} ({'red' if k == 'tall' else 'yellow'})",
        horizontal=True,
        key="active_kind",
    )
    r, g, b = KIND_COLORS[kind]
    stroke_color = f"rgba({r},{g},{b},1.0)"
    fill_color = f"rgba({r},{g},{b},0.35)"

    card = find_card(db, card_name)
    existing_regions = variant_regions(card, texture_url)

    # Build initial drawing from existing regions so they re-render on load.
    initial_objects = []
    for region in existing_regions:
        rkind = region.get("kind", "tall")
        poly = region.get("polygon") or []
        if len(poly) >= 3:
            initial_objects.append(fabric_polygon_object(poly, cw, ch, rkind))
    initial_drawing = {"version": "4.4.0", "objects": initial_objects}

    # Canvas key includes card+variant so switching resets cleanly.
    canvas_key = f"canvas::{card_name}::{texture_url}"

    canvas_result = st_canvas(
        fill_color=fill_color,
        stroke_color=stroke_color,
        stroke_width=2,
        background_image=img.resize((cw, ch)),
        update_streamlit=True,
        height=ch,
        width=cw,
        drawing_mode=drawing_mode,
        initial_drawing=initial_drawing,
        key=canvas_key,
    )

    col_save, col_clear, col_info = st.columns([1, 1, 3])

    with col_info:
        st.markdown(
            "**How to draw:** click to place vertices, double-click to close "
            "the polygon. Pick the kind above before drawing each polygon. "
            "Existing polygons load in their saved color."
        )

    # Debug pane: shows the raw fabric objects + extracted polygons so we
    # can diagnose coordinate-recovery issues.
    with st.expander("Debug: raw fabric objects on canvas", expanded=False):
        if canvas_result is not None and canvas_result.json_data is not None:
            objs = canvas_result.json_data.get("objects", []) or []
            st.write(f"{len(objs)} object(s) on canvas")
            for i, obj in enumerate(objs):
                fields = {
                    k: obj.get(k)
                    for k in (
                        "type",
                        "left",
                        "top",
                        "width",
                        "height",
                        "scaleX",
                        "scaleY",
                        "angle",
                        "originX",
                        "originY",
                        "pathOffset",
                    )
                }
                st.write(f"**obj #{i + 1}** ({obj.get('type')})", fields)
                if obj.get("type") == "polygon":
                    pts = obj.get("points") or []
                    st.write(f"  points ({len(pts)}): first 3 = {pts[:3]}")
                elif obj.get("type") == "path":
                    pth = obj.get("path") or []
                    st.write(f"  path ({len(pth)} segs): first 3 = {pth[:3]}")
                poly = extract_polygon_from_fabric(obj, cw, ch)
                if poly is not None:
                    st.write(f"  extracted (norm): first 3 = {poly[:3]}")
                    st.write(
                        f"  extracted (px): first 3 = "
                        f"{[(round(p[0] * cw, 1), round(p[1] * ch, 1)) for p in poly[:3]]}"
                    )
                else:
                    st.write("  extracted: <skipped — unsupported type or <3 pts>")
        else:
            st.write("No canvas data yet.")

    if col_save.button("Save regions", type="primary"):
        if canvas_result is None or canvas_result.json_data is None:
            st.warning("Nothing on the canvas yet.")
        else:
            new_regions: list[dict] = []
            for obj in canvas_result.json_data.get("objects", []) or []:
                # Try to recover the kind:
                # 1. fabric `kind` custom field if we set it on initial_drawing,
                # 2. otherwise infer from stroke color.
                obj_kind = obj.get("kind")
                if obj_kind not in KIND_COLORS:
                    obj_kind = _infer_kind_from_stroke(obj.get("stroke", "")) or kind
                poly = extract_polygon_from_fabric(obj, cw, ch)
                if poly is None:
                    continue
                new_regions.append({"kind": obj_kind, "polygon": poly})

            # Reload db to avoid clobbering concurrent edits, mutate in place.
            db_fresh = load_db()
            card_fresh = find_card(db_fresh, card_name)
            if card_fresh is None:
                st.error(f"Card '{card_name}' not found in DB on save.")
                return
            variant = find_or_create_variant(card_fresh, texture_url)
            variant["regions"] = new_regions
            save_db(db_fresh)
            st.success(f"Saved {len(new_regions)} region(s) for '{card_name}' / variant.")

    if col_clear.button("Clear all polygons for this variant"):
        db_fresh = load_db()
        card_fresh = find_card(db_fresh, card_name)
        if card_fresh is None:
            st.error(f"Card '{card_name}' not found in DB.")
            return
        variant = find_or_create_variant(card_fresh, texture_url)
        variant["regions"] = []
        save_db(db_fresh)
        st.success("Cleared regions. Reload (R) to refresh canvas.")

    # Status pane: show what's currently saved on disk for this variant.
    st.subheader("Saved regions (on disk)")
    saved = variant_regions(find_card(load_db(), card_name), texture_url)
    if not saved:
        st.write("None.")
    else:
        for i, r_ in enumerate(saved):
            poly_preview = ", ".join(f"({x:.3f},{y:.3f})" for x, y in r_.get("polygon", [])[:3])
            n = len(r_.get("polygon", []))
            row_l, row_r = st.columns([6, 1])
            row_l.write(f"{i + 1}. kind={r_.get('kind')}  vertices={n}  start: {poly_preview} ...")
            if row_r.button("Delete", key=f"del_{card_name}_{texture_url}_{i}"):
                db_fresh = load_db()
                card_fresh = find_card(db_fresh, card_name)
                if card_fresh is None:
                    st.error(f"Card '{card_name}' not found in DB.")
                else:
                    variant = find_or_create_variant(card_fresh, texture_url)
                    regions = variant.get("regions") or []
                    if 0 <= i < len(regions):
                        regions.pop(i)
                        variant["regions"] = regions
                        save_db(db_fresh)
                        st.success(f"Deleted region #{i + 1}. Reload (R) to refresh canvas.")
                        st.rerun()


def _infer_kind_from_stroke(stroke: str) -> str | None:
    """Map an rgba(...) stroke string back to a kind name."""
    if not stroke:
        return None
    s = stroke.replace(" ", "").lower()
    for k, (r, g, b) in KIND_COLORS.items():
        if f"rgba({r},{g},{b}" in s or f"rgb({r},{g},{b}" in s:
            return k
    return None


if __name__ == "__main__":
    main()
