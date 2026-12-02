-- Geometry: footprint type, raycast probe, polygon ops, transform.
-- Pure functions only — depends only on Movement for unit conversion —
-- with ONE documented exception (S92, owner ruling 2): the probe cache
-- (Geometry._footprint_cache) behind Geometry.probe_footprint. It is session
-- memory only (never in State, never saved), cleared at each new game by
-- Placement.start() through Geometry.clear_footprint_cache().

Geometry = {}

-- =========================================================
-- Footprint construction
-- =========================================================

---@class Footprint
---@field polygons table[]    Array of polygons; each polygon is {{x,z}, ...} (CCW)
---@field bounds table        {min_x, min_z, max_x, max_z} cached AABB
---@field origin table        {x, z} piece center at probe time
---@field rotation_y number   Piece Y rotation (degrees) at probe time

---Construct a Footprint from raw polygons. Caches AABB bounds.
---@param polygons table[]
---@param origin table
---@param rotation_y number
---@return Footprint
function Geometry.make_footprint(polygons, origin, rotation_y)
    local min_x, min_z = math.huge, math.huge
    local max_x, max_z = -math.huge, -math.huge
    for _, poly in ipairs(polygons) do
        for _, v in ipairs(poly) do
            if v[1] < min_x then
                min_x = v[1]
            end
            if v[1] > max_x then
                max_x = v[1]
            end
            if v[2] < min_z then
                min_z = v[2]
            end
            if v[2] > max_z then
                max_z = v[2]
            end
        end
    end
    return {
        polygons = polygons,
        bounds = { min_x = min_x, min_z = min_z, max_x = max_x, max_z = max_z },
        origin = origin,
        rotation_y = rotation_y,
    }
end

-- =========================================================
-- Polygon ops
-- =========================================================

---Even-odd ray cast point-in-polygon test (points on edge classified arbitrarily).
---@param p table {x, z}
---@param polygon table[] {{x,z}, ...}
---@return boolean
function Geometry.point_in_polygon(p, polygon)
    local px, pz = p[1], p[2]
    local inside = false
    local n = #polygon
    local j = n
    for i = 1, n do
        local xi, zi = polygon[i][1], polygon[i][2]
        local xj, zj = polygon[j][1], polygon[j][2]
        if ((zi > pz) ~= (zj > pz)) and (px < (xj - xi) * (pz - zi) / (zj - zi) + xi) then
            inside = not inside
        end
        j = i
    end
    return inside
end

---@param p table {x, z}
---@param fp Footprint
---@return boolean
function Geometry.point_in_footprint(p, fp)
    local b = fp.bounds
    if p[1] < b.min_x or p[1] > b.max_x or p[2] < b.min_z or p[2] > b.max_z then
        return false
    end
    if Geometry.point_in_polygon ~= Geometry._stock_point_in_polygon then
        for _, poly in ipairs(fp.polygons) do
            if Geometry.point_in_polygon(p, poly) then
                return true
            end
        end
        return false
    end
    -- S182 speed fix: point_in_polygon inlined (its own statements on the same values, one call less a polygon)
    for _, polygon in ipairs(fp.polygons) do
        local px, pz = p[1], p[2]
        local inside = false
        local n = #polygon
        local j = n
        for i = 1, n do
            local xi, zi = polygon[i][1], polygon[i][2]
            local xj, zj = polygon[j][1], polygon[j][2]
            if ((zi > pz) ~= (zj > pz)) and (px < (xj - xi) * (pz - zi) / (zj - zi) + xi) then
                inside = not inside
            end
            j = i
        end
        if inside then
            return true
        end
    end
    return false
end

---S182: the stock point_in_polygon, so point_in_footprint's inlined copy can tell a replaced one (always honoured).
Geometry._stock_point_in_polygon = Geometry.point_in_polygon
---S182: the stock point_in_footprint (Geometry._splits_ok).
Geometry._stock_point_in_footprint = Geometry.point_in_footprint

---Squared distance from point p to segment ab.
---@param p table
---@param a table
---@param b table
---@return number
function Geometry._point_to_segment_distance_sq(p, a, b)
    local abx, abz = b[1] - a[1], b[2] - a[2]
    local apx, apz = p[1] - a[1], p[2] - a[2]
    local len_sq = abx * abx + abz * abz
    if len_sq < 1e-9 then
        return apx * apx + apz * apz
    end
    local t = (apx * abx + apz * abz) / len_sq
    if t < 0 then
        t = 0
    elseif t > 1 then
        t = 1
    end
    local cx, cz = a[1] + t * abx, a[2] + t * abz
    local dx, dz = p[1] - cx, p[2] - cz
    return dx * dx + dz * dz
end

---S182: the stock _point_to_segment_distance_sq, so the inlined copies can tell a replaced one (always honoured).
Geometry._stock_p2s = Geometry._point_to_segment_distance_sq

---@param center table {x, z}
---@param radius number
---@param fp Footprint
---@return boolean
function Geometry.circle_overlaps_footprint(center, radius, fp)
    local b = fp.bounds
    if center[1] + radius < b.min_x or center[1] - radius > b.max_x then
        return false
    end
    if center[2] + radius < b.min_z or center[2] - radius > b.max_z then
        return false
    end
    if Geometry.point_in_footprint(center, fp) then
        return true
    end
    return Geometry._circle_edges_within(center, radius, fp)
end

---S182: the edge half of circle_overlaps_footprint -- is any edge of `fp`
---within `radius` of `center` (`<=` on the squares)? -- for a caller that
---already knows the bounds test passed and the centre is outside. With the
---stock _point_to_segment_distance_sq its body is inlined: the same
---statements on the same values, so every square and every comparison is the
---old one.
---@param center table {x, z}
---@param radius number
---@param fp Footprint
---@return boolean
function Geometry._circle_edges_within(center, radius, fp)
    local r_sq = radius * radius
    if Geometry._point_to_segment_distance_sq ~= Geometry._stock_p2s then
        for _, poly in ipairs(fp.polygons) do
            local n = #poly
            for i = 1, n do
                local j = (i % n) + 1
                if Geometry._point_to_segment_distance_sq(center, poly[i], poly[j]) <= r_sq then
                    return true
                end
            end
        end
        return false
    end
    for _, poly in ipairs(fp.polygons) do
        local n = #poly
        for i = 1, n do
            local j = (i % n) + 1
            -- _point_to_segment_distance_sq(center, poly[i], poly[j]), its statements in order
            local a, b = poly[i], poly[j]
            local abx, abz = b[1] - a[1], b[2] - a[2]
            local apx, apz = center[1] - a[1], center[2] - a[2]
            local len_sq = abx * abx + abz * abz
            if len_sq < 1e-9 then
                if apx * apx + apz * apz <= r_sq then
                    return true
                end
            else
                local t = (apx * abx + apz * abz) / len_sq
                if t < 0 then
                    t = 0
                elseif t > 1 then
                    t = 1
                end
                local cx, cz = a[1] + t * abx, a[2] + t * abz
                local dx, dz = center[1] - cx, center[2] - cz
                if dx * dx + dz * dz <= r_sq then
                    return true
                end
            end
        end
    end
    return false
end

---Is a circle FULLY contained by a footprint? The strict counterpart to
---`circle_overlaps_footprint`, which is true for any contact at all.
---
---A circle lies inside a simple polygon iff its centre is inside AND its
---distance to every edge is >= the radius: the centre-inside test rules out
---the polygon sitting entirely within the circle, and the edge-distance test
---rules out the rim poking through a side.
---
---Multi-polygon convention matches its two siblings: a footprint is a list of
---polygons treated as a UNION, and the test is satisfied by any ONE component
---containing the circle (`point_in_footprint` and `circle_overlaps_footprint`
---likewise short-circuit on the first component that answers yes). Per
---component rather than "inside the footprint and clear of every edge in it",
---because the components produced by `_trace_contours` are disjoint blobs and
---a neighbouring blob's edge is not a wall of the one you are standing in.
---The conservative residue: two components that TOUCH form a shape whose
---shared seam still reads as an edge, so a circle straddling that seam is
---reported false. No shipped footprint has touching components.
---@param center table {x, z}
---@param radius number
---@param fp Footprint
---@return boolean
function Geometry.circle_inside_footprint(center, radius, fp)
    local b = fp.bounds
    if center[1] - radius < b.min_x or center[1] + radius > b.max_x then
        return false
    end
    if center[2] - radius < b.min_z or center[2] + radius > b.max_z then
        return false
    end
    local r_sq = radius * radius
    for _, poly in ipairs(fp.polygons) do
        if Geometry.point_in_polygon(center, poly) then
            local clear = true
            local n = #poly
            for i = 1, n do
                local j = (i % n) + 1
                if Geometry._point_to_segment_distance_sq(center, poly[i], poly[j]) < r_sq then
                    clear = false
                    break
                end
            end
            if clear then
                return true
            end
        end
    end
    return false
end

---Signed area of a polygon in the (x, z) plane. Positive when the ring winds
---counter-clockwise with z read as the second axis. Used to recover a
---polygon's orientation (authored polygons come both ways) and to sanity-check
---an offset result.
---@param poly table[] {{x,z}, ...}
---@return number
function Geometry.polygon_signed_area(poly)
    local n = poly and #poly or 0
    if n < 3 then
        return 0
    end
    local acc = 0
    local j = n
    for i = 1, n do
        acc = acc + (poly[j][1] * poly[i][2] - poly[i][1] * poly[j][2])
        j = i
    end
    return acc / 2
end

--- Above this vertex count the O(n^2) simplicity test is skipped and the
--- polygon is reported non-simple. Offset rings in this engine run to ~45
--- vertices; anything an order of magnitude past that is not worth the frames.
local MAX_SIMPLICITY_VERTS = 128

---Does the polygon's boundary cross itself anywhere? Adjacent edges share an
---endpoint by construction and `_segments_intersect` only reports PROPER
---crossings, so they are skipped rather than special-cased.
---@param poly table[] {{x,z}, ...}
---@return boolean
function Geometry.polygon_is_simple(poly)
    local n = poly and #poly or 0
    if n < 3 or n > MAX_SIMPLICITY_VERTS then
        return false
    end
    for i = 1, n do
        local a1, a2 = poly[i], poly[i % n + 1]
        for j = i + 1, n do
            local adjacent = (j == i + 1) or (i == 1 and j == n)
            if not adjacent then
                if Geometry._segments_intersect(a1, a2, poly[j], poly[j % n + 1]) then
                    return false
                end
            end
        end
    end
    return true
end

--- Refuse to offset a corner sharper than this, expressed as sin(half the
--- interior angle) -- the factor the miter length is divided by. 0.2 caps the
--- miter at 5x the offset distance; past that the "offset" is a spike that
--- resembles nothing.
local MIN_MITER_SIN = 0.2

--- Largest arc a single segment may span when rounding an outward corner
--- (radians). Each segment is a TANGENT to the true arc, so it lies outside it
--- by 1/cos(step/2) - 1 at worst: 0.9% at 15 degrees.
local MAX_ARC_STEP = math.rad(15)

--- Edges shorter than this fraction of the offset distance are welded away
--- first. Hand-traced region polygons carry 0.03"-0.08" hairs whose corners
--- turn nearly 180 degrees; at a 0.75" base that is a miter 65x the offset
--- distance -- a 49" spike -- and the whole polygon then gets refused. Below
--- this scale the vertex is tracing noise, not geometry.
local WELD_FRACTION = 0.15

---Offset a simple polygon by `delta`: positive grows it outward (dilate),
---negative shrinks it inward (erode). Each vertex is moved along its angle
---bisector far enough to sit exactly `|delta|` from BOTH adjacent edge lines --
---a miter join, the same construction a stroke renderer uses.
---
---🔴 WHAT THIS APPROXIMATION DOES, precisely, because the caller's safety
---argument depends on it:
---
---  * **Convex polygons: exact.** Erosion of a convex polygon by a disk is the
---    intersection of its inward-offset edge half-planes, which is what the
---    miter construction produces. Every footprint this engine builds is convex
---    -- `_trace_contours` returns convex hulls, `obb_footprint` a rectangle --
---    so the eroded ring is the true erosion there.
---  * **Convex corners under DILATION: over-draws.** A true dilation rounds an
---    outward corner; the miter squares it off outside that arc. The result is
---    always a SUPERSET of the true dilation.
---  * **Concave (reflex) corners: under-draws on erosion, exact on dilation.**
---    A reflex corner erodes to a circular arc of radius |delta| centred on the
---    vertex; the miter point sits at |delta|/sin(half-angle) from it, i.e.
---    FARTHER in, so the eroded ring stays inside the true erosion. Dilating a
---    reflex corner is genuinely sharp, so the miter is exact.
---  * **Sharp corners and self-intersection: refused.** A corner sharper than
---    MIN_MITER_SIN, a 180-degree spike, or a result whose signed area flipped
---    sign or moved the wrong way (an eroded ring must shrink, a dilated one
---    must grow -- a bow-tie's even-odd area collapses, which is how one is
---    caught) returns nil. Callers decide what nil means; for an overlay,
---    drawing nothing where a ring was wanted is the safe direction and drawing
---    a bounding box where a keep-out was wanted is the safe direction.
---
---The one residue: on a CONCAVE polygon an offset edge can stray within |delta|
---of a NON-adjacent edge of the same ring without any vertex test noticing. No
---footprint in this engine is concave; authored region polygons can be, and
---they are only ever dilated, where straying outward is harmless.
---@param poly table[] {{x,z}, ...}
---@param delta number Positive = outward, negative = inward.
---@return table[]|nil offset polygon, or nil when it cannot be built safely.
function Geometry._offset_polygon_uncached(poly, delta)
    if type(poly) ~= "table" or type(delta) ~= "number" then
        return nil
    end
    -- Collapse repeated vertices: a zero-length edge has no direction, so no
    -- normal and no bisector.
    local pts = {}
    for _, v in ipairs(poly) do
        local last = pts[#pts]
        if not last or math.abs(last[1] - v[1]) > 1e-9 or math.abs(last[2] - v[2]) > 1e-9 then
            table.insert(pts, { v[1], v[2] })
        end
    end
    while #pts >= 2 do
        local first, last = pts[1], pts[#pts]
        if math.abs(first[1] - last[1]) <= 1e-9 and math.abs(first[2] - last[2]) <= 1e-9 then
            table.remove(pts)
        else
            break
        end
    end
    if #pts < 3 then
        return nil
    end
    if delta == 0 then
        return pts
    end
    -- Weld the tracing hairs away (see WELD_FRACTION). Dropping a vertex moves
    -- the boundary by at most the welded edge's length, so when anything was
    -- welded the offset is pushed OUT by the same tolerance -- a dilation grows
    -- a hair more, an erosion shrinks a hair more. Both stay on the safe side
    -- of the true offset, which is the property the ambush overlay rests on.
    local weld_eps = math.abs(delta) * WELD_FRACTION
    local welded = false
    while #pts > 3 do
        local before = #pts
        for i = 1, before do
            local j = i % before + 1
            local dx, dz = pts[j][1] - pts[i][1], pts[j][2] - pts[i][2]
            if dx * dx + dz * dz < weld_eps * weld_eps then
                table.remove(pts, j)
                welded = true
                break
            end
        end
        if #pts == before then
            break
        end
    end
    local n = #pts
    if n < 3 then
        return nil
    end
    if welded then
        delta = delta + (delta > 0 and weld_eps or -weld_eps)
    end
    local area0 = Geometry.polygon_signed_area(pts)
    if math.abs(area0) < 1e-9 then
        return nil
    end
    local orient = area0 > 0 and 1 or -1
    local out = {}
    for i = 1, n do
        local prev = pts[(i - 2) % n + 1]
        local cur = pts[i]
        local nxt = pts[i % n + 1]
        local e1x, e1z = cur[1] - prev[1], cur[2] - prev[2]
        local e2x, e2z = nxt[1] - cur[1], nxt[2] - cur[2]
        local l1 = math.sqrt(e1x * e1x + e1z * e1z)
        local l2 = math.sqrt(e2x * e2x + e2z * e2z)
        if l1 < 1e-9 or l2 < 1e-9 then
            return nil
        end
        e1x, e1z = e1x / l1, e1z / l1
        e2x, e2z = e2x / l2, e2z / l2
        -- Outward normal of an edge (dx, dz) is (dz, -dx) on a CCW ring.
        local n1x, n1z = orient * e1z, orient * -e1x
        local n2x, n2z = orient * e2z, orient * -e2x
        local bx, bz = n1x + n2x, n1z + n2z
        local bl = math.sqrt(bx * bx + bz * bz)
        if bl < 1e-9 then
            return nil
        end
        bx, bz = bx / bl, bz / bl
        local sin_half = bx * n1x + bz * n1z
        -- Convex or reflex, for the ring's own winding.
        local convex = orient * (e1x * e2z - e1z * e2x) > 0
        local steps = 1
        if delta > 0 and convex then
            -- A true dilation ROUNDS an outward corner. One miter vertex
            -- circumscribes that arc by 1/cos(turn/2), which on the authored
            -- rock polygons cost 34% of the legal area to a handful of acute
            -- corners. Subdividing into tangent segments keeps the result a
            -- superset of the arc while hugging it to under a percent.
            local c = sin_half
            if c > 1 then
                c = 1
            elseif c < -1 then
                c = -1
            end
            steps = math.ceil(2 * math.acos(c) / MAX_ARC_STEP)
            if steps < 1 then
                steps = 1
            end
        end
        if steps <= 1 then
            -- Single miter vertex: exact for an eroded convex corner and for a
            -- dilated reflex one (a notch stays sharp), conservative for an
            -- eroded reflex one.
            if sin_half < MIN_MITER_SIN then
                return nil
            end
            local t = delta / sin_half
            table.insert(out, { cur[1] + bx * t, cur[2] + bz * t })
        else
            -- Walk the outward normal from n1 to n2 in `steps` equal turns,
            -- placing each vertex where consecutive tangent lines meet: half a
            -- step in, at radius delta/cos(step/2). At steps == 1 this reduces
            -- to the miter above, which is what makes it a strict refinement.
            local cos_turn = n1x * n2x + n1z * n2z
            if cos_turn > 1 then
                cos_turn = 1
            elseif cos_turn < -1 then
                cos_turn = -1
            end
            local sign = (n1x * n2z - n1z * n2x) >= 0 and 1 or -1
            local step = sign * math.acos(cos_turn) / steps
            local radius = delta / math.cos(math.abs(step) / 2)
            for j = 1, steps do
                local a = (j - 0.5) * step
                local ca, sa = math.cos(a), math.sin(a)
                -- Rotate n1 by `a` in the (x, z) plane.
                local ux = n1x * ca - n1z * sa
                local uz = n1x * sa + n1z * ca
                table.insert(out, { cur[1] + ux * radius, cur[2] + uz * radius })
            end
        end
    end
    local area1 = Geometry.polygon_signed_area(out)
    if area1 * area0 <= 0 then
        return nil
    end
    if delta < 0 and math.abs(area1) >= math.abs(area0) then
        return nil
    end
    if delta > 0 and math.abs(area1) <= math.abs(area0) then
        return nil
    end
    -- A ring that crosses itself is not usable by anything that fills or tests
    -- it: an even-odd point test reads the doubled-back lobe as OUTSIDE the
    -- polygon, which on the shipped Deathshroud Mire punched one hole in the
    -- keep-out ring big enough for a base to sit in refused ground. The area
    -- checks above miss it -- that lobe cost only 3% of the ring's area.
    if not Geometry.polygon_is_simple(out) then
        return nil
    end
    -- Every vertex must be at least |delta| clear of the ORIGINAL boundary.
    -- Each one is |delta| from its two adjacent edge LINES by construction, and
    -- nothing so far looks at any other edge -- which is the documented residue
    -- of a per-vertex offset on a concave ring, and also how eroding an 8"
    -- square by 5" returned a 2" square instead of nothing: every vertex kept
    -- its winding and passed through the middle, ending 3" from a boundary it
    -- was supposed to be 5" clear of. This is the check that makes "the offset
    -- never lands closer to the shape than it claims" true rather than argued.
    local need = math.abs(delta) * (1 - 1e-9)
    for _, v in ipairs(out) do
        local best = math.huge
        for k = 1, n do
            local d = Geometry._point_to_segment_distance_sq(v, pts[k], pts[k % n + 1])
            if d < best then
                best = d
            end
        end
        if best < need * need then
            return nil
        end
    end
    return out
end

---Results of Geometry.offset_polygon, keyed by the polygon's own numbers and
---the delta: key -> ring, or false for a refused (nil) offset. Content-keyed,
---so an entry can never go stale; emptied when it reaches OFFSET_CACHE_MAX.
Geometry._offset_cache = {}
Geometry._offset_cache_n = 0
Geometry.OFFSET_CACHE_MAX = 600

---Geometry._offset_polygon_uncached, remembered (S99). Profiled live in one
---bot-vs-bot game: 262 calls, 7.2 s in all (27 ms each, most of it the
---self-intersection check), for a few dozen distinct (ring, delta) pairs --
---the keep-out lines and halos of terrain that does not move are rebuilt on
---every placement turn, and drawing a husk's keep-out lines froze the game for
---about a second. The answer for a ring and a delta is a pure function of
---those numbers, so it is computed once. Every call returns FRESH tables (a
---caller may edit its ring), and a refusal (nil) is remembered as one.
---@param poly table[] {{x,z}, ...}
---@param delta number Positive = outward, negative = inward.
---@return table[]|nil offset polygon, or nil when it cannot be built safely.
function Geometry.offset_polygon(poly, delta)
    if type(poly) ~= "table" or type(delta) ~= "number" then
        return nil
    end
    local parts = { string.format("%.15g", delta) }
    local n = 1
    for _, v in ipairs(poly) do
        if type(v) ~= "table" or type(v[1]) ~= "number" or type(v[2]) ~= "number" then
            return Geometry._offset_polygon_uncached(poly, delta)
        end
        parts[n + 1] = string.format("%.15g", v[1])
        parts[n + 2] = string.format("%.15g", v[2])
        n = n + 2
    end
    local key = table.concat(parts, ",")
    local hit = Geometry._offset_cache[key]
    if hit == nil then
        hit = Geometry._offset_polygon_uncached(poly, delta) or false
        if Geometry._offset_cache_n >= Geometry.OFFSET_CACHE_MAX then
            Geometry._offset_cache = {}
            Geometry._offset_cache_n = 0
        end
        Geometry._offset_cache[key] = hit
        Geometry._offset_cache_n = Geometry._offset_cache_n + 1
        if hit then
            -- the stored ring is never handed out: the first caller gets a copy too
            local own = {}
            for i, v in ipairs(hit) do
                own[i] = { v[1], v[2] }
            end
            Geometry._offset_cache[key] = own
        end
    end
    if hit == false then
        return nil
    end
    local out = {}
    for i, v in ipairs(hit) do
        out[i] = { v[1], v[2] }
    end
    return out
end

---S98 round 4: the grid step of Geometry.dilation_rings, inches (at most; a
---third of the radius when that is smaller).
Geometry.DILATION_CELL = 0.15
--- S98 round 4: dilation_rings results by polygon table, then radius (weak keys:
--- a region's polygon is built once and never edited in place).
Geometry._dilation_cache = setmetatable({}, { __mode = "k" })

---S98 round 4 (owner: husk keep-out lines drawn as "plain rectangles"): the
---outline of `poly` grown by `r` -- every point at distance `r` from the
---polygon, outside it: the boundary of the set Geometry.circle_overlaps_footprint
---refuses for a circle of radius `r`. For polygons offset_polygon refuses (a
---hand-traced region's sharp jags; its caller then drew the bounding box):
---marching squares over the signed distance minus `r` on a DILATION_CELL grid,
---each crossing refined by bisection on its grid edge, so every point is on the
---true curve. Saddles resolve by the cell centre. Rings come back unordered and
---unoriented (an overlay draws them as they are); a concave region can yield a
---hole ring too. Cached per (poly, r).
---@param poly table[]|nil {{x,z}, ...}
---@param r number
---@return table[] rings { {{x,z}, ...}, ... } (empty when there is nothing to grow)
function Geometry.dilation_rings(poly, r)
    if type(poly) ~= "table" or #poly < 3 or type(r) ~= "number" or r ~= r or r <= 0 then
        return {}
    end
    local by_r = Geometry._dilation_cache[poly]
    if by_r and by_r[r] then
        return by_r[r]
    end
    local n = #poly
    local x0, z0, x1, z1 = math.huge, math.huge, -math.huge, -math.huge
    for _, v in ipairs(poly) do
        x0, x1 = math.min(x0, v[1]), math.max(x1, v[1])
        z0, z1 = math.min(z0, v[2]), math.max(z1, v[2])
    end
    -- h < 2r (h <= r/3): a grid edge whose ends differ in sign never reaches a point INSIDE the region farther
    -- than r from its boundary, so the bisection below may use the unsigned distance.
    local h = math.min(Geometry.DILATION_CELL, r / 3)
    x0, z0 = x0 - r - 2 * h, z0 - r - 2 * h
    local nx = math.ceil((x1 + r + 2 * h - x0) / h)
    local nz = math.ceil((z1 + r + 2 * h - z0) / h)
    -- S98 round 4 perf (live: the first build of a board's husk rings stalled TTS ~7 s in MoonSharp): every edge
    -- with its box grown by the band width; node distances only inside an edge's band, inside/outside per row.
    local band = r + 2 * h
    local E = {}
    for i = 1, n do
        local a, b = poly[i], poly[i % n + 1]
        local dx, dz = b[1] - a[1], b[2] - a[2]
        E[i] = {
            ax = a[1],
            az = a[2],
            dx = dx,
            dz = dz,
            l2 = dx * dx + dz * dz,
            lox = math.min(a[1], b[1]) - band,
            hix = math.max(a[1], b[1]) + band,
            loz = math.min(a[2], b[2]) - band,
            hiz = math.max(a[2], b[2]) + band,
        }
    end
    local function d2_edge(e, x, z)
        local t = e.l2 > 0 and ((x - e.ax) * e.dx + (z - e.az) * e.dz) / e.l2 or 0
        if t < 0 then
            t = 0
        elseif t > 1 then
            t = 1
        end
        local qx, qz = e.ax + t * e.dx - x, e.az + t * e.dz - z
        return qx * qx + qz * qz
    end
    -- Unsigned distance minus r near the boundary (math.huge beyond every band): the bisection's field.
    local function f(x, z)
        local best = math.huge
        for i = 1, n do
            local e = E[i]
            if x >= e.lox and x <= e.hix and z >= e.loz and z <= e.hiz then
                local d2 = d2_edge(e, x, z)
                if d2 < best then
                    best = d2
                end
            end
        end
        return math.sqrt(best) - r
    end
    local dist2 = {}
    for i = 0, nx do
        dist2[i] = {}
    end
    for k = 1, n do
        local e = E[k]
        local i0, i1 = math.max(0, math.floor((e.lox - x0) / h)), math.min(nx, math.ceil((e.hix - x0) / h))
        local j0, j1 = math.max(0, math.floor((e.loz - z0) / h)), math.min(nz, math.ceil((e.hiz - z0) / h))
        for i = i0, i1 do
            local col, x = dist2[i], x0 + i * h
            for j = j0, j1 do
                local d2 = d2_edge(e, x, z0 + j * h)
                if d2 < (col[j] or math.huge) then
                    col[j] = d2
                end
            end
        end
    end
    local val = {}
    for i = 0, nx do
        val[i] = {}
    end
    for j = 0, nz do
        -- Inside or out along the row: the even-odd crossings of the row line (Geometry.point_in_polygon's rule).
        local z = z0 + j * h
        local xs = {}
        for k = 1, n do
            local a, b = poly[k], poly[k % n + 1]
            if (a[2] > z) ~= (b[2] > z) then
                xs[#xs + 1] = (b[1] - a[1]) * (z - a[2]) / (b[2] - a[2]) + a[1]
            end
        end
        table.sort(xs)
        local c = 1
        for i = 0, nx do
            local x = x0 + i * h
            while xs[c] and xs[c] <= x do
                c = c + 1
            end
            local d = math.sqrt(dist2[i][j] or math.huge)
            val[i][j] = ((c - 1) % 2 == 1) and (-d - r) or (d - r)
        end
    end
    local pts = {}
    -- The crossing on grid edge `key` between nodes (ia, ja) and (ib, jb).
    local function cross(key, ia, ja, ib, jb)
        if pts[key] then
            return key
        end
        local ax, az = x0 + ia * h, z0 + ja * h
        local bx, bz = x0 + ib * h, z0 + jb * h
        local fa = val[ia][ja]
        local lo, hi = 0, 1
        for _ = 1, 7 do -- h / 128: well under a thousandth of an inch at the 0.15" cell
            local m = (lo + hi) / 2
            local fm = f(ax + (bx - ax) * m, az + (bz - az) * m)
            if (fm < 0) == (fa < 0) then
                lo = m
            else
                hi = m
            end
        end
        local m = (lo + hi) / 2
        pts[key] = { ax + (bx - ax) * m, az + (bz - az) * m }
        return key
    end
    local adj = {}
    local function link(a, b)
        adj[a] = adj[a] or {}
        adj[b] = adj[b] or {}
        table.insert(adj[a], b)
        table.insert(adj[b], a)
    end
    for i = 0, nx - 1 do
        for j = 0, nz - 1 do
            local ia, ib, ic, id = val[i][j] < 0, val[i + 1][j] < 0, val[i + 1][j + 1] < 0, val[i][j + 1] < 0
            local e = {}
            if ia ~= ib then
                e.bottom = cross("h" .. i .. "," .. j, i, j, i + 1, j)
            end
            if ib ~= ic then
                e.right = cross("v" .. (i + 1) .. "," .. j, i + 1, j, i + 1, j + 1)
            end
            if id ~= ic then
                e.top = cross("h" .. i .. "," .. (j + 1), i, j + 1, i + 1, j + 1)
            end
            if ia ~= id then
                e.left = cross("v" .. i .. "," .. j, i, j, i, j + 1)
            end
            if e.bottom and e.right and e.top and e.left then
                -- Saddle: the centre decides which pair of corners connects.
                local centre_in = f(x0 + (i + 0.5) * h, z0 + (j + 0.5) * h) < 0
                if centre_in == ia then
                    link(e.bottom, e.right)
                    link(e.top, e.left)
                else
                    link(e.left, e.bottom)
                    link(e.right, e.top)
                end
            else
                local found = {}
                for _, k in ipairs({ "bottom", "right", "top", "left" }) do
                    if e[k] then
                        table.insert(found, e[k])
                    end
                end
                if #found == 2 then
                    link(found[1], found[2])
                end
            end
        end
    end
    local rings, seen = {}, {}
    for start in pairs(adj) do
        if not seen[start] then
            local ring, prev, cur = {}, nil, start
            while cur and not seen[cur] do
                seen[cur] = true
                table.insert(ring, pts[cur])
                local nb = adj[cur]
                local nxt = nil
                for _, k in ipairs(nb) do
                    if k ~= prev and not seen[k] then
                        nxt = k
                        break
                    end
                end
                prev, cur = cur, nxt
            end
            if #ring >= 3 then
                table.insert(rings, ring)
            end
        end
    end
    Geometry._dilation_cache[poly] = by_r or {}
    Geometry._dilation_cache[poly][r] = rings
    return rings
end

---Axis-aligned extents of a footprint's polygons with a Y rotation UNDONE.
---
---`make_footprint` caches the AABB of the world polygons it is handed, and
---those are already rotated -- so a 16" square piece turned 45 degrees reports
---bounds of 22.63". Anything that reads those bounds as "the prefab is this
---big" (terrain.lua's texture-space region mapping did) inflates the piece by
---its own rotation. Rotating the vertices back by -rotation_y first gives the
---prefab's own extents. Extents are translation-invariant, so the pivot only
---has to be consistent, not correct.
---@param fp Footprint
---@param rotation_y number Degrees the polygons are currently rotated by.
---@return number size_x
---@return number size_z
function Geometry.unrotated_extents(fp, rotation_y)
    if not fp or not fp.polygons then
        return 0, 0
    end
    local ox, oz = 0, 0
    if fp.origin then
        ox, oz = fp.origin[1] or 0, fp.origin[2] or 0
    end
    local rad = math.rad(-(rotation_y or 0))
    local cos_r, sin_r = math.cos(rad), math.sin(rad)
    local min_x, min_z = math.huge, math.huge
    local max_x, max_z = -math.huge, -math.huge
    for _, poly in ipairs(fp.polygons) do
        for _, v in ipairs(poly) do
            local lx, lz = v[1] - ox, v[2] - oz
            local rx = lx * cos_r + lz * sin_r
            local rz = -lx * sin_r + lz * cos_r
            if rx < min_x then
                min_x = rx
            end
            if rx > max_x then
                max_x = rx
            end
            if rz < min_z then
                min_z = rz
            end
            if rz > max_z then
                max_z = rz
            end
        end
    end
    if min_x > max_x or min_z > max_z then
        return 0, 0
    end
    return max_x - min_x, max_z - min_z
end

---Squared distance between two segments ab and cd (sufficient when segments don't intersect;
---containment check is the caller's responsibility).
---@return number
function Geometry._segment_to_segment_distance_sq(a, b, c, d)
    if Geometry._point_to_segment_distance_sq ~= Geometry._stock_p2s then
        local da = Geometry._point_to_segment_distance_sq(a, c, d)
        local db = Geometry._point_to_segment_distance_sq(b, c, d)
        local dc = Geometry._point_to_segment_distance_sq(c, a, b)
        local dd = Geometry._point_to_segment_distance_sq(d, a, b)
        return math.min(da, db, dc, dd)
    end
    -- S182 speed fix: the four point-to-segment squares inlined (Geometry._p2s4: the same statements on the same
    -- values), the minimum still taken by math.min (the VM's own NaN rule)
    local da, db, dc, dd = Geometry._p2s4(a[1], a[2], b[1], b[2], c[1], c[2], d[1], d[2])
    return math.min(da, db, dc, dd)
end

---S182: the four squares _segment_to_segment_distance_sq takes the least of --
---p2s(a; c, d), p2s(b; c, d), p2s(c; a, b), p2s(d; a, b), where p2s is
---_point_to_segment_distance_sq's body -- from the eight coordinates. Each is
---computed by p2s's own statements in its order (the coordinates read once
---each: plain tables, no metamethod reads in between).
---@return number da, number db, number dc, number dd
function Geometry._p2s4(ax, az, bx, bz, cx, cz, dx, dz)
    -- segment c-d, points a and b
    local sx, sz = dx - cx, dz - cz
    local len_sq = sx * sx + sz * sz
    local da, db, dc, dd -- every one is set on both branches below (not a loop: no stale value to fear)
    if len_sq < 1e-9 then
        local px, pz = ax - cx, az - cz
        da = px * px + pz * pz
        px, pz = bx - cx, bz - cz
        db = px * px + pz * pz
    else
        local px, pz = ax - cx, az - cz
        local t = (px * sx + pz * sz) / len_sq
        if t < 0 then
            t = 0
        elseif t > 1 then
            t = 1
        end
        local qx, qz = ax - (cx + t * sx), az - (cz + t * sz)
        da = qx * qx + qz * qz
        px, pz = bx - cx, bz - cz
        t = (px * sx + pz * sz) / len_sq
        if t < 0 then
            t = 0
        elseif t > 1 then
            t = 1
        end
        qx, qz = bx - (cx + t * sx), bz - (cz + t * sz)
        db = qx * qx + qz * qz
    end
    -- segment a-b, points c and d
    sx, sz = bx - ax, bz - az
    len_sq = sx * sx + sz * sz
    if len_sq < 1e-9 then
        local px, pz = cx - ax, cz - az
        dc = px * px + pz * pz
        px, pz = dx - ax, dz - az
        dd = px * px + pz * pz
    else
        local px, pz = cx - ax, cz - az
        local t = (px * sx + pz * sz) / len_sq
        if t < 0 then
            t = 0
        elseif t > 1 then
            t = 1
        end
        local qx, qz = cx - (ax + t * sx), cz - (az + t * sz)
        dc = qx * qx + qz * qz
        px, pz = dx - ax, dz - az
        t = (px * sx + pz * sz) / len_sq
        if t < 0 then
            t = 0
        elseif t > 1 then
            t = 1
        end
        qx, qz = dx - (ax + t * sx), dz - (az + t * sz)
        dd = qx * qx + qz * qz
    end
    return da, db, dc, dd
end

---Distance between two footprints' cached bounding boxes (0 when they touch or
---overlap): a LOWER BOUND on Geometry.polygon_min_distance, at four compares.
---S98: lets a "closer than d?" test skip the edge walk for a far pair (the walk
---is ~15 ms a call in MoonSharp). nil when either footprint has no bounds.
---@param fp_a Footprint
---@param fp_b Footprint
---@return number|nil
function Geometry.bounds_gap(fp_a, fp_b)
    local a, b = fp_a and fp_a.bounds, fp_b and fp_b.bounds
    if not (a and b) then
        return nil
    end
    local dx = math.max(0, a.min_x - b.max_x, b.min_x - a.max_x)
    local dz = math.max(0, a.min_z - b.max_z, b.min_z - a.max_z)
    return math.sqrt(dx * dx + dz * dz)
end

---@param fp_a Footprint
---@param fp_b Footprint
---@return number distance Minimum distance, 0 if footprints overlap.
function Geometry.polygon_min_distance(fp_a, fp_b)
    -- Containment check via any vertex inside the other footprint = overlap.
    for _, poly in ipairs(fp_a.polygons) do
        for _, v in ipairs(poly) do
            if Geometry.point_in_footprint(v, fp_b) then
                return 0
            end
        end
    end
    for _, poly in ipairs(fp_b.polygons) do
        for _, v in ipairs(poly) do
            if Geometry.point_in_footprint(v, fp_a) then
                return 0
            end
        end
    end
    -- Edge-to-edge minimum distance over all polygon pairs.
    if
        Geometry.MIN_DIST_PRUNE
        and Geometry._segment_to_segment_distance_sq == Geometry._stock_dist.seg
        and Geometry._point_to_segment_distance_sq == Geometry._stock_dist.pt
    then
        return math.sqrt(Geometry._min_edge_distance_sq_pruned(fp_a, fp_b))
    end
    local min_sq = math.huge
    for _, poly_a in ipairs(fp_a.polygons) do
        local na = #poly_a
        for i = 1, na do
            local ia = poly_a[i]
            local ib = poly_a[(i % na) + 1]
            for _, poly_b in ipairs(fp_b.polygons) do
                local nb = #poly_b
                for j = 1, nb do
                    local ja = poly_b[j]
                    local jb = poly_b[(j % nb) + 1]
                    local d = Geometry._segment_to_segment_distance_sq(ia, ib, ja, jb)
                    if d < min_sq then
                        min_sq = d
                    end
                end
            end
        end
    end
    return math.sqrt(min_sq)
end

---S101b: switch for the pruned edge walk of polygon_min_distance (a PURE
---speedup). false = every edge pair is measured, as before.
Geometry.MIN_DIST_PRUNE = true

---Absolute slack (TTS units) of the prune's box test: far above the
---rounding of the distance arithmetic on board coordinates (about 1e-13).
Geometry.MIN_DIST_SLACK = 1e-6

---The stock distance readers the prune's bound is proved against; a
---replaced one is honoured (the full walk runs).
Geometry._stock_dist = {
    seg = Geometry._segment_to_segment_distance_sq,
    pt = Geometry._point_to_segment_distance_sq,
}

---Is every vertex of `poly` a table holding numbers at [1] and [2]? (A
---polygon that is not is never pruned, so no comparison can throw where the
---old walk did not.)
---@return boolean
function Geometry._numeric_poly(poly)
    for i = 1, #poly do
        local v = poly[i]
        if type(v) ~= "table" or type(v[1]) ~= "number" or type(v[2]) ~= "number" then
            return false
        end
    end
    return true
end

---S101b: the edge-to-edge minimum of polygon_min_distance (squared), the same
---pairs visited in the same order, skipping a pair only when it cannot lower
---the running minimum. Exact because:
---  * a pair whose edge boxes are more than sqrt(min) + MIN_DIST_SLACK apart
---    on one axis has every point of one edge that far from every point of the
---    other, so each of the four point-to-segment distances
---    _segment_to_segment_distance_sq takes the least of is that far too, and
---    its computed square (rounding about 1e-13) is still > the running
---    minimum: the old `d < min_sq` would have been false. The same holds for
---    a whole polygon of B when the edge is that far from B's vertex box (every
---    edge of B lies inside it);
---  * every pair NOT skipped is measured by the same call, in the same order,
---    so the running minimum takes the same values, ending at the same number.
---A polygon with a non-number vertex is never pruned. A NaN needs no check:
---it fails every comparison (it never widens a box nor makes a pair "far"),
---and a distance it enters is NaN, which the minimum ignores, as before; the
---distances it does not enter come from finite points inside the boxes.
---@param fp_a Footprint
---@param fp_b Footprint
---@return number min_sq
function Geometry._min_edge_distance_sq_pruned(fp_a, fp_b)
    local slack = Geometry.MIN_DIST_SLACK
    local seg_dist = Geometry._segment_to_segment_distance_sq
    -- each polygon of B: its edges' boxes and its vertex box (false: never pruned)
    local polys_b = fp_b.polygons
    local boxes = {}
    for k, poly_b in ipairs(polys_b) do
        local nb = #poly_b
        if nb > 0 and Geometry._numeric_poly(poly_b) then
            local ex0, ex1, ez0, ez1 = {}, {}, {}, {}
            local x0, x1, z0, z1 = math.huge, -math.huge, math.huge, -math.huge
            for j = 1, nb do
                local p, q = poly_b[j], poly_b[(j % nb) + 1]
                local px, qx, pz, qz = p[1], q[1], p[2], q[2]
                if qx < px then
                    px, qx = qx, px
                end
                if qz < pz then
                    pz, qz = qz, pz
                end
                ex0[j], ex1[j], ez0[j], ez1[j] = px, qx, pz, qz
                if px < x0 then
                    x0 = px
                end
                if qx > x1 then
                    x1 = qx
                end
                if pz < z0 then
                    z0 = pz
                end
                if qz > z1 then
                    z1 = qz
                end
            end
            boxes[k] = { x0, x1, z0, z1, ex0, ex1, ez0, ez1 }
        else
            boxes[k] = false
        end
    end
    local min_sq = math.huge
    local reach = math.huge
    for _, poly_a in ipairs(fp_a.polygons) do
        local na = #poly_a
        local numeric_a = Geometry._numeric_poly(poly_a)
        for i = 1, na do
            local ia = poly_a[i]
            local ib = poly_a[(i % na) + 1]
            local ax0, ax1, az0, az1 = nil, nil, nil, nil
            if numeric_a then
                ax0, ax1, az0, az1 = ia[1], ib[1], ia[2], ib[2]
                if ax1 < ax0 then
                    ax0, ax1 = ax1, ax0
                end
                if az1 < az0 then
                    az0, az1 = az1, az0
                end
            end
            for k, poly_b in ipairs(polys_b) do
                local nb = #poly_b
                local bb = numeric_a and boxes[k] or false
                if
                    not (
                        bb
                        and (bb[1] - ax1 > reach or ax0 - bb[2] > reach or bb[3] - az1 > reach or az0 - bb[4] > reach)
                    )
                then
                    for j = 1, nb do
                        local far = false
                        if bb then
                            far = bb[5][j] - ax1 > reach
                                or ax0 - bb[6][j] > reach
                                or bb[7][j] - az1 > reach
                                or az0 - bb[8][j] > reach
                        end
                        if not far then
                            local d = seg_dist(ia, ib, poly_b[j], poly_b[(j % nb) + 1])
                            if d < min_sq then
                                min_sq = d
                                reach = math.sqrt(min_sq) + slack
                            end
                        end
                    end
                end
            end
        end
    end
    return min_sq
end

---Signed area of the triangle p, q, r (twice it): > 0 counter-clockwise.
---S142: hoisted out of _segments_intersect, which used to allocate it as a
---closure on every call (the same arithmetic, so the same results).
local function ccw(p, q, r)
    return (q[1] - p[1]) * (r[2] - p[2]) - (q[2] - p[2]) * (r[1] - p[1])
end

---Test if two segments (a-b) and (c-d) intersect.
---@return boolean
function Geometry._segments_intersect(a, b, c, d)
    local d1 = ccw(c, d, a)
    local d2 = ccw(c, d, b)
    -- S178 speed fix: the second pair only when the first straddles (the answer is false otherwise; pure arithmetic)
    if not ((d1 > 0 and d2 < 0) or (d1 < 0 and d2 > 0)) then
        return false
    end
    local d3 = ccw(a, b, c)
    local d4 = ccw(a, b, d)
    if (d3 > 0 and d4 < 0) or (d3 < 0 and d4 > 0) then
        return true
    end
    return false
end

---S178 speed fix: the stock crossing test, so the inlined edge loop below can tell a replaced one (always honoured).
Geometry._stock_segments_intersect = Geometry._segments_intersect

---@param a table {x, z}
---@param b table {x, z}
---@param fp Footprint
---@return boolean
function Geometry.segment_intersects_footprint(a, b, fp)
    local bb = fp.bounds
    local seg_min_x = math.min(a[1], b[1])
    local seg_max_x = math.max(a[1], b[1])
    local seg_min_z = math.min(a[2], b[2])
    local seg_max_z = math.max(a[2], b[2])
    if seg_max_x < bb.min_x or seg_min_x > bb.max_x then
        return false
    end
    if seg_max_z < bb.min_z or seg_min_z > bb.max_z then
        return false
    end

    if Geometry.point_in_footprint(a, fp) or Geometry.point_in_footprint(b, fp) then
        return true
    end
    if Geometry._segments_intersect ~= Geometry._stock_segments_intersect then
        for _, poly in ipairs(fp.polygons) do
            local n = #poly
            for i = 1, n do
                local j = (i % n) + 1
                if Geometry._segments_intersect(a, b, poly[i], poly[j]) then
                    return true
                end
            end
        end
        return false
    end
    -- S178 speed fix: _segments_intersect(a, b, c, d) inlined, cut short as it is. The orientations are ccw's own
    -- expressions operand for operand -- ccw(c, d, a) = (d[1] - c[1]) * (a[2] - c[2]) - (d[2] - c[2]) * (a[1] - c[1]),
    -- ccw(a, b, c) = (b[1] - a[1]) * (c[2] - a[2]) - (b[2] - a[2]) * (c[1] - a[1]) -- with each difference computed
    -- once (the same double), so every sign and every answer is the old one (s178_geometry_exact_spec).
    local ax, az, bx, bz = a[1], a[2], b[1], b[2]
    local sx, sz = bx - ax, bz - az
    for _, poly in ipairs(fp.polygons) do
        local n = #poly
        for i = 1, n do
            local c, d = poly[i], poly[(i % n) + 1]
            local cx, cz, dx, dz = c[1], c[2], d[1], d[2]
            local ex, ez = dx - cx, dz - cz
            local d1 = ex * (az - cz) - ez * (ax - cx)
            local d2 = ex * (bz - cz) - ez * (bx - cx)
            if (d1 > 0 and d2 < 0) or (d1 < 0 and d2 > 0) then
                local d3 = sx * (cz - az) - sz * (cx - ax)
                local d4 = sx * (dz - az) - sz * (dx - ax)
                if (d3 > 0 and d4 < 0) or (d3 < 0 and d4 > 0) then
                    return true
                end
            end
        end
    end
    return false
end

---S182: the stock segment_intersects_footprint, so a caller of the split below can tell a replaced one.
Geometry._stock_segment_intersects_footprint = Geometry.segment_intersects_footprint

---S182 speed fix: segment_intersects_footprint(a, b, fp) for a caller that
---has just found point_in_footprint(a, fp) false (with the stock
---point_in_footprint): the same bounds test (skipped when `boxed` -- the
---caller ran that very test, the same expressions on the same values, and it
---passed), then `point_in_footprint(b, fp)` alone (`false or x` is x: both are
---pure), then the same edge crossings. The answer is the stock one's.
---@param a table {x, z}
---@param b table {x, z}
---@param fp Footprint
---@param boxed boolean|nil
---@return boolean
function Geometry._segment_intersects_a_out(a, b, fp, boxed)
    if not boxed then
        local bb = fp.bounds
        local seg_min_x = math.min(a[1], b[1])
        local seg_max_x = math.max(a[1], b[1])
        local seg_min_z = math.min(a[2], b[2])
        local seg_max_z = math.max(a[2], b[2])
        if seg_max_x < bb.min_x or seg_min_x > bb.max_x then
            return false
        end
        if seg_max_z < bb.min_z or seg_min_z > bb.max_z then
            return false
        end
    end
    if Geometry.point_in_footprint(b, fp) then
        return true
    end
    if Geometry._segments_intersect ~= Geometry._stock_segments_intersect then
        for _, poly in ipairs(fp.polygons) do
            local n = #poly
            for i = 1, n do
                local j = (i % n) + 1
                if Geometry._segments_intersect(a, b, poly[i], poly[j]) then
                    return true
                end
            end
        end
        return false
    end
    local ax, az, bx, bz = a[1], a[2], b[1], b[2]
    local sx, sz = bx - ax, bz - az
    for _, poly in ipairs(fp.polygons) do
        local n = #poly
        for i = 1, n do
            local c, d = poly[i], poly[(i % n) + 1]
            local cx, cz, dx, dz = c[1], c[2], d[1], d[2]
            local ex, ez = dx - cx, dz - cz
            local d1 = ex * (az - cz) - ez * (ax - cx)
            local d2 = ex * (bz - cz) - ez * (bx - cx)
            if (d1 > 0 and d2 < 0) or (d1 < 0 and d2 > 0) then
                local d3 = sx * (cz - az) - sz * (cx - ax)
                local d4 = sx * (dz - az) - sz * (dx - ax)
                if (d3 > 0 and d4 < 0) or (d3 < 0 and d4 > 0) then
                    return true
                end
            end
        end
    end
    return false
end

---S182: the stock circle_overlaps_footprint (for the split below).
Geometry._stock_circle_overlaps_footprint = Geometry.circle_overlaps_footprint

---S182 speed fix: circle_overlaps_footprint(center, radius, fp) for a caller
---that has just found point_in_footprint(center, fp) false: the same bounds
---tests, then the edge half alone (`false or x` is x).
---@param center table {x, z}
---@param radius number
---@param fp Footprint
---@return boolean
function Geometry._circle_overlaps_c_out(center, radius, fp)
    local b = fp.bounds
    if center[1] + radius < b.min_x or center[1] - radius > b.max_x then
        return false
    end
    if center[2] + radius < b.min_z or center[2] - radius > b.max_z then
        return false
    end
    return Geometry._circle_edges_within(center, radius, fp)
end

---S182: may a caller use the two splits above in place of the stock pair? True while every function the stock
---pair calls (and the pair itself) is the stock one.
---@return boolean
function Geometry._splits_ok()
    return Geometry.segment_intersects_footprint == Geometry._stock_segment_intersects_footprint
        and Geometry.circle_overlaps_footprint == Geometry._stock_circle_overlaps_footprint
        and Geometry.point_in_footprint == Geometry._stock_point_in_footprint
end

--- S142: scratch list of touch parameters for segment_meets_footprint_interior
--- (one table for the session, emptied by count, not reallocated per call).
local _touch_ts = {}

---Is the point strictly inside `poly`, at least `eps` from every edge?
local function _strictly_inside(px, pz, poly, eps_sq)
    local p = { px, pz }
    if not Geometry.point_in_polygon(p, poly) then
        return false
    end
    local n = #poly
    for i = 1, n do
        if Geometry._point_to_segment_distance_sq(p, poly[i], poly[(i % n) + 1]) < eps_sq then
            return false
        end
    end
    return true
end

---S142: does the segment a -> b meet the INTERIOR of `fp` -- cross an edge,
---end inside, or run across the inside through vertices only? The last case
---is what segment_intersects_footprint misses: its edge test
---(_segments_intersect) is strict, so a chord entering and leaving exactly
---at two vertices reads as clear (measured on the real Deathshroud Mire
---terrain_4 polygon, the chord through (1.608, -0.225) and (-0.642, 2.025)).
---Built for the Obscuring trace only; segment_intersects_footprint and its
---other callers keep their results. Every parameter t where the segment
---touches an edge (closed test) is collected per polygon, and the midpoint
---of each consecutive pair is tested strictly inside (clear of the boundary,
---so a run ALONG an edge stays outside). `a_outside` = the caller already
---knows `a` is not inside (skips that test -- the trace hoists it).
---@param a table {x, z}
---@param b table {x, z}
---@param fp Footprint
---@param a_outside boolean|nil
---@return boolean
function Geometry.segment_meets_footprint_interior(a, b, fp, a_outside)
    local bb = fp.bounds
    local ax, az, bx, bz = a[1], a[2], b[1], b[2]
    if math.max(ax, bx) < bb.min_x or math.min(ax, bx) > bb.max_x then
        return false
    end
    if math.max(az, bz) < bb.min_z or math.min(az, bz) > bb.max_z then
        return false
    end
    -- Strict edge crossings first (a line behind the mire usually stops at
    -- its first edge), inlined: _segments_intersect's own arithmetic.
    for _, poly in ipairs(fp.polygons) do
        local n = #poly
        for i = 1, n do
            local c, d = poly[i], poly[(i % n) + 1]
            local cx, cz, ex, ez = c[1], c[2], d[1] - c[1], d[2] - c[2]
            local d1 = ex * (az - cz) - ez * (ax - cx)
            local d2 = ex * (bz - cz) - ez * (bx - cx)
            if (d1 > 0 and d2 < 0) or (d1 < 0 and d2 > 0) then
                local fx, fz = bx - ax, bz - az
                local d3 = fx * (cz - az) - fz * (cx - ax)
                local d4 = fx * (d[2] - az) - fz * (d[1] - ax)
                if (d3 > 0 and d4 < 0) or (d3 < 0 and d4 > 0) then
                    return true
                end
            end
        end
    end
    if not a_outside and Geometry.point_in_footprint(a, fp) then
        return true
    end
    if Geometry.point_in_footprint(b, fp) then
        return true
    end
    -- Only vertex touches remain possible: collect them and test between.
    local dx, dz = bx - ax, bz - az
    local len_sq = dx * dx + dz * dz
    if len_sq < 1e-12 then
        return false
    end
    local eps = 1e-9
    local eps_sq = 1e-12
    for _, poly in ipairs(fp.polygons) do
        local n = #poly
        local m = 0
        for i = 1, n do
            local v = poly[i]
            -- a vertex ON the segment (|cross| ~ 0, 0 <= t <= 1)
            local cr = dx * (v[2] - az) - dz * (v[1] - ax)
            if cr * cr <= eps_sq * len_sq then
                local t = ((v[1] - ax) * dx + (v[2] - az) * dz) / len_sq
                if t >= -eps and t <= 1 + eps then
                    m = m + 1
                    _touch_ts[m] = t
                end
            end
        end
        if m >= 2 then
            -- insertion sort: m is tiny (the vertices on one chord)
            for i = 2, m do
                local t = _touch_ts[i]
                local j = i - 1
                while j >= 1 and _touch_ts[j] > t do
                    _touch_ts[j + 1] = _touch_ts[j]
                    j = j - 1
                end
                _touch_ts[j + 1] = t
            end
            for i = 1, m - 1 do
                local t0, t1 = _touch_ts[i], _touch_ts[i + 1]
                if t1 - t0 > eps then
                    local tm = (t0 + t1) / 2
                    if _strictly_inside(ax + tm * dx, az + tm * dz, poly, eps_sq) then
                        return true
                    end
                end
            end
        end
    end
    return false
end

---@param fp Footprint
---@param rect table {min_x, max_x, min_z, max_z}
---@return boolean
function Geometry.footprint_inside_rect(fp, rect)
    for _, poly in ipairs(fp.polygons) do
        for _, v in ipairs(poly) do
            if v[1] < rect.min_x or v[1] > rect.max_x then
                return false
            end
            if v[2] < rect.min_z or v[2] > rect.max_z then
                return false
            end
        end
    end
    return true
end

---Transform a footprint to a new world position and rotation.
---Rotates each vertex around the *new* origin by (new_rotation_y - fp.rotation_y),
---applied as TTS yaw (CW around +Y, so (dx, dz) -> (dz, -dx) for +90 deg).
---@param fp Footprint
---@param new_pos table {x, z}
---@param new_rotation_y number
---@return Footprint
function Geometry.transform_footprint(fp, new_pos, new_rotation_y)
    local delta_rot = new_rotation_y - fp.rotation_y
    local rad = math.rad(delta_rot)
    local cos_r, sin_r = math.cos(rad), math.sin(rad)
    local out_polys = {}
    for _, poly in ipairs(fp.polygons) do
        local new_poly = {}
        for _, v in ipairs(poly) do
            local lx = v[1] - fp.origin[1]
            local lz = v[2] - fp.origin[2]
            local rx = lx * cos_r + lz * sin_r
            local rz = -lx * sin_r + lz * cos_r
            table.insert(new_poly, { rx + new_pos[1], rz + new_pos[2] })
        end
        table.insert(out_polys, new_poly)
    end
    return Geometry.make_footprint(out_polys, { new_pos[1], new_pos[2] }, new_rotation_y)
end

---Build a Footprint from an axis-aligned bounding box plus Y rotation.
---Used as fallback when probe_footprint can't sample the asset.
---@param center table {x, y, z}
---@param size table {x, y, z}  -- as returned by getBoundsNormalized().size
---@param rotation_y number
---@return Footprint
function Geometry.obb_footprint(center, size, rotation_y)
    local hx, hz = size.x / 2, size.z / 2
    local local_corners = {
        { -hx, -hz },
        { hx, -hz },
        { hx, hz },
        { -hx, hz },
    }
    local rad = math.rad(rotation_y)
    local cos_r, sin_r = math.cos(rad), math.sin(rad)
    local poly = {}
    for _, v in ipairs(local_corners) do
        local lx, lz = v[1], v[2]
        local rx = lx * cos_r + lz * sin_r
        local rz = -lx * sin_r + lz * cos_r
        table.insert(poly, { rx + center.x, rz + center.z })
    end
    return Geometry.make_footprint({ poly }, { center.x, center.z }, rotation_y)
end

-- =========================================================
-- Raycast probe pipeline
-- =========================================================

---Build a 2D occupancy bitmap by raycasting downward over the piece's AABB.
---@param obj table TTS object
---@param resolution number Inches between samples
---@return table grid {min_x, min_z, cell_size, cells = {[i] = {[j] = bool}}}
function Geometry._sample_bitmap(obj, resolution)
    local pos = obj.getPosition()
    local bounds = obj.getBoundsNormalized()
    local size = bounds.size
    local center = bounds.center or pos
    local hx, hz = size.x / 2 + 0.5, size.z / 2 + 0.5
    local min_x, max_x = center.x - hx, center.x + hx
    local min_z, max_z = center.z - hz, center.z + hz
    local cells_x = math.ceil((max_x - min_x) / resolution)
    local cells_z = math.ceil((max_z - min_z) / resolution)
    local cells = {}
    local hit_count = 0
    local target_guid = obj.getGUID()
    local table_y = pos.y
    for i = 1, cells_x do
        cells[i] = {}
        for j = 1, cells_z do
            local sx = min_x + (i - 0.5) * resolution
            local sz = min_z + (j - 0.5) * resolution
            local hits = Physics.cast({
                origin = { sx, table_y + 4, sz },
                direction = { 0, -1, 0 },
                max_distance = 6,
                type = 1,
            })
            local matched = false
            if hits then
                for _, hit in ipairs(hits) do
                    if hit.hit_object and hit.hit_object.getGUID and hit.hit_object.getGUID() == target_guid then
                        matched = true
                        break
                    end
                end
            end
            cells[i][j] = matched
            if matched then
                hit_count = hit_count + 1
            end
        end
    end
    return {
        min_x = min_x,
        min_z = min_z,
        cell_size = resolution,
        cells_x = cells_x,
        cells_z = cells_z,
        cells = cells,
        hit_count = hit_count,
    }
end

---Andrew's monotone chain convex hull.
---@param pts table[] List of {x, z}
---@return table[] hull CCW
function Geometry._convex_hull(pts)
    if #pts < 3 then
        return pts
    end
    local sorted = {}
    for _, p in ipairs(pts) do
        table.insert(sorted, { p[1], p[2] })
    end
    table.sort(sorted, function(a, b)
        if a[1] == b[1] then
            return a[2] < b[2]
        end
        return a[1] < b[1]
    end)
    local function cross(o, a, b)
        return (a[1] - o[1]) * (b[2] - o[2]) - (a[2] - o[2]) * (b[1] - o[1])
    end
    local lower = {}
    for _, p in ipairs(sorted) do
        while #lower >= 2 and cross(lower[#lower - 1], lower[#lower], p) <= 0 do
            table.remove(lower)
        end
        table.insert(lower, p)
    end
    local upper = {}
    for i = #sorted, 1, -1 do
        local p = sorted[i]
        while #upper >= 2 and cross(upper[#upper - 1], upper[#upper], p) <= 0 do
            table.remove(upper)
        end
        table.insert(upper, p)
    end
    table.remove(lower)
    table.remove(upper)
    local hull = {}
    for _, p in ipairs(lower) do
        table.insert(hull, p)
    end
    for _, p in ipairs(upper) do
        table.insert(hull, p)
    end
    return hull
end

---How far (in cells, Chebyshev) two occupied cells may be and still belong to
---one component. 2 = a gap of at most ONE empty cell, in x, z or diagonally.
---S98: a piece's collider can have single-cell seams where the downward probe
---ray slips through (measured live: Starcast Halls, a flat 9.25" x 7.5" tile,
---traced as three polygons across two empty columns). Parts further apart
---than one empty cell stay separate components.
Geometry.PROBE_SEAM_REACH = 2

---Trace polygons from a binary grid via flood-fill components and convex-hull
---approximation. Pathologically concave shapes are over-bounded, but still
---tighter than a circle. A marching-squares replacement is a possible follow-up.
---Cells join a component across a gap of up to one empty cell
---(Geometry.PROBE_SEAM_REACH), so a probe seam does not split a piece.
---@param grid table {cells = [i][j] = bool, cells_x, cells_z}
---@return table[] polygons in world coords
function Geometry._trace_contours(grid)
    -- S99 (profiled live: 8 calls a game, 12.9 s in all, one call 4.5 s with the
    -- game frozen). Same components in the same order, same hulls -- pinned
    -- against the S98 implementation in spec/s99_trace_contours_spec.lua -- for a
    -- fraction of the work:
    --   * a cell is marked when it is PUSHED, so it is pushed once (it was
    --     pushed once per neighbour, up to 24 times, a fresh table each);
    --   * the stack holds two integers per cell, in two flat arrays;
    --   * the hull gets only each column's lowest and highest cell. Every other
    --     cell of that column lies between those two, so the hull of the
    --     extremes IS the hull of all of them (it used to sort four corners of
    --     every cell: 9000 points for a large piece).
    local cells_x, cells_z = grid.cells_x, grid.cells_z
    local cells = grid.cells
    local visited = {}
    for i = 1, cells_x do
        visited[i] = {}
    end
    local reach = Geometry.PROBE_SEAM_REACH or 1
    local size, min_x, min_z = grid.cell_size, grid.min_x, grid.min_z
    local polygons = {}
    local stack_i, stack_j = {}, {}
    for i = 1, cells_x do
        for j = 1, cells_z do
            if cells[i][j] and not visited[i][j] then
                -- one component: its lowest and highest cell in every column
                local lo, hi = {}, {}
                local first_col, last_col = i, i
                local top = 1
                stack_i[1], stack_j[1] = i, j
                visited[i][j] = true
                while top > 0 do
                    local ci, cj = stack_i[top], stack_j[top]
                    top = top - 1
                    local l = lo[ci]
                    if l == nil then
                        lo[ci], hi[ci] = cj, cj
                        if ci < first_col then
                            first_col = ci
                        elseif ci > last_col then
                            last_col = ci
                        end
                    elseif cj < l then
                        lo[ci] = cj
                    elseif cj > hi[ci] then
                        hi[ci] = cj
                    end
                    local i0, i1 = ci - reach, ci + reach
                    if i0 < 1 then
                        i0 = 1
                    end
                    if i1 > cells_x then
                        i1 = cells_x
                    end
                    local j0, j1 = cj - reach, cj + reach
                    if j0 < 1 then
                        j0 = 1
                    end
                    if j1 > cells_z then
                        j1 = cells_z
                    end
                    for ni = i0, i1 do
                        local col, seen = cells[ni], visited[ni]
                        for nj = j0, j1 do
                            if col[nj] and not seen[nj] then
                                seen[nj] = true
                                top = top + 1
                                stack_i[top], stack_j[top] = ni, nj
                            end
                        end
                    end
                end
                local pts = {}
                local n = 0
                for ci = first_col, last_col do
                    local l = lo[ci]
                    if l then
                        local x0 = min_x + (ci - 1) * size
                        local x1 = min_x + ci * size
                        local h = hi[ci]
                        local z0 = min_z + (l - 1) * size
                        local z1 = min_z + l * size
                        pts[n + 1], pts[n + 2] = { x0, z0 }, { x1, z0 }
                        pts[n + 3], pts[n + 4] = { x1, z1 }, { x0, z1 }
                        n = n + 4
                        if h ~= l then
                            z0 = min_z + (h - 1) * size
                            z1 = min_z + h * size
                            pts[n + 1], pts[n + 2] = { x0, z0 }, { x1, z0 }
                            pts[n + 3], pts[n + 4] = { x1, z1 }, { x0, z1 }
                            n = n + 4
                        end
                    end
                end
                local hull = Geometry._convex_hull(pts)
                if #hull >= 3 then
                    table.insert(polygons, hull)
                end
            end
        end
    end
    return polygons
end

---Probe a TTS object's footprint via raycasts -- always, uncached (the
---grid behind Geometry.probe_footprint; ~1.3 s live for a large piece).
---@param guid string
---@param opts table|nil {resolution = 0.25}
---@return Footprint|nil
function Geometry.probe_footprint_raw(guid, opts)
    opts = opts or {}
    local resolution = opts.resolution or 0.25
    local obj = getObjectFromGUID(guid)
    if not obj or not obj.getPosition or not obj.getBoundsNormalized then
        return nil
    end
    if not Physics or not Physics.cast then
        return nil
    end
    local grid = Geometry._sample_bitmap(obj, resolution)
    if grid.hit_count == 0 then
        return nil
    end
    local polygons = Geometry._trace_contours(grid)
    if #polygons == 0 then
        return nil
    end
    local pos = obj.getPosition()
    local rot = obj.getRotation()
    return Geometry.make_footprint(polygons, { pos.x, pos.z }, rot.y or 0)
end

-- =========================================================
-- Probe cache (S92, owner ruling 2)
-- =========================================================

---Per-piece cache of probed footprints: guid -> { sig = string, fp = Footprint }.
---Session memory only -- never in State (State.serialize is a whitelist and
---the undo snapshot), so a reload starts it empty.
Geometry._footprint_cache = {}

---A piece tilted beyond this (degrees, |rot.x| or |rot.z|) is probed raw:
---the probe is a 2-D top-down silhouette, and a tilted piece's is not the
---flat one re-posed.
Geometry.PROBE_CACHE_TILT_DEG = 5

---Forget every cached footprint (each new game; specs).
function Geometry.clear_footprint_cache()
    Geometry._footprint_cache = {}
    Geometry._raw_probes = {}
end

---Signed degrees in (-180, 180].
local function _signed_deg(d)
    if type(d) ~= "number" then
        return 0
    end
    d = d % 360
    if d > 180 then
        d = d - 360
    end
    return d
end

---What makes a probed footprint reusable for `obj`: the probe resolution,
---its scale, and its model (name + custom-object mesh / diffuse / collider).
---Position and yaw are NOT in it -- the cached footprint is re-posed.
---@return string
local function _probe_signature(obj, resolution)
    local parts = { tostring(resolution) }
    local okS, sc = pcall(function()
        return obj.getScale and obj.getScale()
    end)
    if okS and type(sc) == "table" then
        parts[#parts + 1] = string.format("%.4f,%.4f,%.4f", sc.x or 0, sc.y or 0, sc.z or 0)
    else
        parts[#parts + 1] = "-"
    end
    local okN, name = pcall(function()
        return obj.getName and obj.getName()
    end)
    parts[#parts + 1] = okN and tostring(name) or "-"
    local okC, co = pcall(function()
        return obj.getCustomObject and obj.getCustomObject()
    end)
    if okC and type(co) == "table" then
        parts[#parts + 1] = tostring(co.mesh) .. "," .. tostring(co.diffuse) .. "," .. tostring(co.collider)
    else
        parts[#parts + 1] = "-"
    end
    return table.concat(parts, "|")
end

---May a probe of `obj` be STORED? (S92 fix round m2: a bad first probe would
---otherwise stand for the whole game.) Not while its custom model is still
---loading (`loading_custom == true`: no full collider yet). A MOVING piece is
---stored on purpose (ruling M5-ctl-7): the probe is synchronous, so its shape
---relative to the object is exact, a tilt mid-fall is caught by the tilt
---gate, and a human's first probe is always the one taken at release. An
---unknown (nil -- headless, mocks) member allows it.
---@return boolean
local function _settled(obj)
    local ok, loading = pcall(function()
        return obj.loading_custom
    end)
    if not ok then
        return false
    end
    return loading ~= true
end

---A deep copy of a footprint (the cache never hands out its own tables).
local function _copy_footprint(fp)
    local polys = {}
    for _, poly in ipairs(fp.polygons) do
        local p = {}
        for _, v in ipairs(poly) do
            p[#p + 1] = { v[1], v[2] }
        end
        polys[#polys + 1] = p
    end
    return Geometry.make_footprint(polys, { fp.origin[1], fp.origin[2] }, fp.rotation_y)
end

---Probe a TTS object's footprint, CACHED per piece per game (S92, owner
---ruling 2). The first probe raycasts (Geometry.probe_footprint_raw) and
---stores a copy; a later probe of the same piece with the same signature
---(resolution, scale, model) re-poses the stored footprint onto the piece's
---current position and yaw (Geometry.transform_footprint) and casts no ray.
---Every return is a fresh table. Never cached: a nil result, a piece
---tilted beyond PROBE_CACHE_TILT_DEG (probed raw, neither served nor stored),
---or one still loading its model (probed raw, not stored; a piece still
---moving IS stored, ruling M5-ctl-7).
---@param guid string
---@param opts table|nil {resolution = 0.25}
---@return Footprint|nil
---S178 round 5 (L2): the last raw probe of each piece and the exact pose it was taken at (Geometry.probe_pose_key):
---the agent bridge's mirror has no physics, so a probe the cache cannot serve (a tilted piece, one still loading its
---model) is served there from this record when the piece stands at that very pose, never computed otherwise. Session
---memory, as the cache (a reload starts it empty); public (a piece's own outline).
Geometry._raw_probes = {}
Geometry._probe_signature = _probe_signature

---The exact pose (and the signature) a raw probe of `obj` is taken at, as text.
---@return string
function Geometry.probe_pose_key(obj, resolution)
    local parts = { _probe_signature(obj, resolution) }
    for _, getter in ipairs({ "getPosition", "getRotation" }) do
        local ok, v = pcall(function()
            return obj[getter] and obj[getter]()
        end)
        if ok and type(v) == "table" then
            parts[#parts + 1] = string.format("%.17g,%.17g,%.17g", v.x or 0, v.y or 0, v.z or 0)
        else
            parts[#parts + 1] = "-"
        end
    end
    return table.concat(parts, "|")
end

local function _probe_raw_recorded(guid, opts, obj, resolution)
    local fp = Geometry.probe_footprint_raw(guid, opts)
    if obj and fp and fp.polygons and #fp.polygons > 0 then
        Geometry._raw_probes[guid] = { key = Geometry.probe_pose_key(obj, resolution), fp = _copy_footprint(fp) }
    end
    return fp
end

function Geometry.probe_footprint(guid, opts)
    local resolution = (opts and opts.resolution) or 0.25
    local obj = getObjectFromGUID and getObjectFromGUID(guid)
    if not obj or not obj.getPosition or not obj.getRotation then
        return Geometry.probe_footprint_raw(guid, opts)
    end
    local rot = obj.getRotation() or {}
    local tilt = Geometry.PROBE_CACHE_TILT_DEG
    if math.abs(_signed_deg(rot.x)) > tilt or math.abs(_signed_deg(rot.z)) > tilt then
        return _probe_raw_recorded(guid, opts, obj, resolution)
    end
    local sig = _probe_signature(obj, resolution)
    local entry = Geometry._footprint_cache[guid]
    if entry and entry.sig == sig then
        local pos = obj.getPosition()
        return Geometry.transform_footprint(entry.fp, { pos.x, pos.z }, rot.y or 0)
    end
    local fp = _probe_raw_recorded(guid, opts, obj, resolution)
    if fp and fp.polygons and #fp.polygons > 0 and _settled(obj) then
        Geometry._footprint_cache[guid] = { sig = sig, fp = _copy_footprint(fp) }
    end
    return fp
end
