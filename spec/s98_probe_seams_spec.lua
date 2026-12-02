-- S98 stage 1: two probe-geometry defects measured live on "Starcast Halls".
--
-- A. Geometry._trace_contours split one flat 9.25" x 7.5" tile into THREE
--    polygons, because the piece's collider has single-cell seams where the
--    downward ray slips through. Cells separated by a gap of at most one cell
--    (in x, z or diagonally) now belong to one component.
-- B. The terrain keep-out ring was each vertex pushed 3" radially from the
--    centroid -- not the 3" edge-to-edge distance the validator enforces. On an
--    elongated hull the ring sat INSIDE forbidden ground. It is now the true
--    outward offset (Geometry.offset_polygon), with a bbox superset fallback.
require("config")
require("state")
require("events")
require("movement")
require("geometry")
require("terrain")
require("placement")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

-- A grid shaped like _sample_bitmap's output. `filled(i, j)` decides each cell.
local function make_grid(cells_x, cells_z, filled, min_x, min_z, cell)
    local cells = {}
    local hits = 0
    for i = 1, cells_x do
        cells[i] = {}
        for j = 1, cells_z do
            local v = filled(i, j) and true or false
            cells[i][j] = v
            if v then
                hits = hits + 1
            end
        end
    end
    return {
        min_x = min_x or 0,
        min_z = min_z or 0,
        cell_size = cell or 0.25,
        cells_x = cells_x,
        cells_z = cells_z,
        cells = cells,
        hit_count = hits,
    }
end

local function poly_bounds(poly)
    local b = { min_x = math.huge, max_x = -math.huge, min_z = math.huge, max_z = -math.huge }
    for _, v in ipairs(poly) do
        b.min_x = math.min(b.min_x, v[1])
        b.max_x = math.max(b.max_x, v[1])
        b.min_z = math.min(b.min_z, v[2])
        b.max_z = math.max(b.max_z, v[2])
    end
    return b
end

describe("S98 A: _trace_contours bridges single-cell probe seams", function()
    -- The Starcast Halls grid: 0.5" padding round a 9.25" x 7.5" tile at a
    -- 0.25" pitch -> 41 x 34 cells, the tile on i = 3..39, j = 3..32, with two
    -- whole empty seam columns where the ray slipped through.
    local CX, CZ = 41, 34
    local MIN_X, MIN_Z = -5.125, -4.25
    local function tile(seams)
        return function(i, j)
            if i < 3 or i > 39 or j < 3 or j > 32 then
                return false
            end
            return not seams[i]
        end
    end

    it("the 34-row tile with two empty seam columns is ONE polygon spanning the whole width", function()
        local grid = make_grid(CX, CZ, tile({ [6] = true, [11] = true }), MIN_X, MIN_Z)
        local polys = Geometry._trace_contours(grid)
        assert.are.equal(1, #polys)
        local b = poly_bounds(polys[1])
        -- Cell i spans [MIN_X + (i-1)*0.25, MIN_X + i*0.25].
        assert.is_true(math.abs(b.min_x - (MIN_X + 2 * 0.25)) < 1e-9, "min_x " .. b.min_x)
        assert.is_true(math.abs(b.max_x - (MIN_X + 39 * 0.25)) < 1e-9, "max_x " .. b.max_x)
        assert.is_true(math.abs(b.min_z - (MIN_Z + 2 * 0.25)) < 1e-9, "min_z " .. b.min_z)
        assert.is_true(math.abs(b.max_z - (MIN_Z + 32 * 0.25)) < 1e-9, "max_z " .. b.max_z)
    end)

    it("the measured live shape (a short sliver, a seam, a strip, a seam, the body) is ONE polygon", function()
        -- Row pattern from the live probe: `..##.####.####...` -- the leftmost
        -- sliver only spans the middle rows.
        local grid = make_grid(CX, CZ, function(i, j)
            if j < 3 or j > 32 then
                return false
            end
            if i == 3 or i == 4 then
                return j >= 13 and j <= 20
            end
            if i == 5 or i == 10 then
                return false
            end
            return i >= 6 and i <= 39
        end, MIN_X, MIN_Z)
        assert.are.equal(1, #Geometry._trace_contours(grid))
    end)

    it("bridges a single-row seam in z", function()
        local grid = make_grid(10, 12, function(i, j)
            return i >= 2 and i <= 9 and j >= 2 and j <= 11 and j ~= 6
        end)
        assert.are.equal(1, #Geometry._trace_contours(grid))
    end)

    it("bridges a one-cell diagonal gap", function()
        local grid = make_grid(10, 10, function(i, j)
            return (i <= 3 and j <= 3) or (i >= 5 and j >= 5)
        end)
        assert.are.equal(1, #Geometry._trace_contours(grid))
    end)

    it("keeps two blobs with a two-cell gap (3 cells apart) as two polygons", function()
        local grid = make_grid(12, 6, function(i, j)
            return j >= 2 and j <= 5 and ((i >= 2 and i <= 4) or (i >= 7 and i <= 10))
        end)
        assert.are.equal(2, #Geometry._trace_contours(grid))
    end)

    it("keeps diagonal blobs two empty cells apart as two polygons", function()
        local grid = make_grid(10, 10, function(i, j)
            return (i <= 3 and j <= 3) or (i >= 6 and j >= 6)
        end)
        assert.are.equal(2, #Geometry._trace_contours(grid))
    end)

    it("through probe_footprint_raw: a seamed piece's raycast footprint is one polygon", function()
        local saved_get = _G.getObjectFromGUID
        _G.Physics = _G.Physics or {}
        local saved_cast = _G.Physics.cast
        local center = { x = 0, y = 1, z = 0 }
        local target = {
            getGUID = function()
                return "halls"
            end,
        }
        _G.getObjectFromGUID = function()
            return {
                getGUID = target.getGUID,
                getPosition = function()
                    return center
                end,
                getRotation = function()
                    return { x = 0, y = 0, z = 0 }
                end,
                getBoundsNormalized = function()
                    return { center = center, size = { x = 9.25, y = 0.2, z = 7.5 } }
                end,
            }
        end
        -- The tile, with ray seams on the lines through x = -4.0 and x = -2.75.
        _G.Physics.cast = function(opts)
            local x, z = opts.origin[1], opts.origin[3]
            local on_tile = x >= -4.625 and x <= 4.625 and z >= -3.75 and z <= 3.75
            local seam = math.abs(x - -4.0) < 0.125 or math.abs(x - -2.75) < 0.125
            if on_tile and not seam then
                return { { hit_object = target } }
            end
            return {}
        end
        local fp = Geometry.probe_footprint_raw("halls", { resolution = 0.25 })
        _G.getObjectFromGUID = saved_get
        _G.Physics.cast = saved_cast
        assert.is_not_nil(fp)
        assert.are.equal(1, #fp.polygons)
        assert.is_true(fp.bounds.min_x < -4.4, "min_x " .. fp.bounds.min_x)
        assert.is_true(fp.bounds.max_x > 4.4, "max_x " .. fp.bounds.max_x)
    end)
end)

describe("S98 B: the terrain keep-out ring is the validator's 3-inch edge distance", function()
    before_each(function()
        State.init()
        Events.reset()
        Terrain.reset()
        Placement.reset()
    end)

    -- A long thin piece: the centroid push underdraws its long edges most.
    local RECT = { { -6, -0.5 }, { 6, -0.5 }, { 6, 0.5 }, { -6, 0.5 } }

    local function entry_for(poly)
        return {
            guid = "long1",
            card_name = "Long",
            footprint = Geometry.make_footprint({ poly }, { 0, 0 }, 0),
        }
    end

    -- A footprint for a single point: a tiny square, so polygon_min_distance --
    -- the validator's own distance test -- measures from (x, z).
    local H = 1e-4
    local function point_fp(x, z)
        return Geometry.make_footprint({ { { x - H, z - H }, { x + H, z - H }, { x + H, z + H }, { x - H, z + H } } }, {
            x,
            z,
        }, 0)
    end

    -- Every point ALONG the drawn ring (vertices and 8 samples per edge). The
    -- vertices alone cannot see the old defect: a centroid push keeps each
    -- convex vertex exactly `distance` from its own corner, and underdraws
    -- only BETWEEN them, along the edges.
    local function ring_samples(pts)
        local out = {}
        local n = #pts
        for k = 1, n do
            local a, b = pts[k], pts[k % n + 1]
            for s = 0, 7 do
                local t = s / 8
                out[#out + 1] = { a[1] + t * (b[1] - a[1]), a[2] + t * (b[2] - a[2]) }
            end
        end
        return out
    end

    local function ring_points(ln)
        local pts = {}
        -- The last point repeats the first (explicit close).
        for k = 1, #ln.points - 1 do
            pts[#pts + 1] = { ln.points[k][1], ln.points[k][3] }
        end
        return pts
    end

    it("every point of the drawn ring is at least MIN_TERRAIN_SPACING from the piece", function()
        local entry = entry_for(RECT)
        State.terrain_pieces = { entry }
        local lines = Placement._build_terrain_keepout_lines()
        assert.are.equal(1, #lines)
        local spacing = Placement.MIN_TERRAIN_SPACING
        for _, v in ipairs(ring_samples(ring_points(lines[1]))) do
            local d = Geometry.polygon_min_distance(point_fp(v[1], v[2]), entry.footprint)
            assert.is_true(d >= spacing - 1e-3, string.format("ring point (%.3f, %.3f) only %.3f away", v[1], v[2], d))
        end
    end)

    it("just inside the ring is refused, just outside is accepted (validator's distance test)", function()
        local entry = entry_for(RECT)
        State.terrain_pieces = { entry }
        local pts = ring_points(Placement._build_terrain_keepout_lines()[1])
        local spacing = Placement.MIN_TERRAIN_SPACING
        local area = Geometry.polygon_signed_area(pts)
        local orient = area > 0 and 1 or -1
        local n = #pts
        assert.is_true(n >= 4)
        for k = 1, n do
            local a, b = pts[k], pts[k % n + 1]
            local ex, ez = b[1] - a[1], b[2] - a[2]
            local len = math.sqrt(ex * ex + ez * ez)
            if len > 1e-6 then
                -- Outward normal of a CCW ring edge is (dz, -dx).
                local nx, nz = orient * ez / len, orient * -ex / len
                local mx, mz = (a[1] + b[1]) / 2, (a[2] + b[2]) / 2
                local inside = Geometry.polygon_min_distance(point_fp(mx - nx * 0.05, mz - nz * 0.05), entry.footprint)
                local outside = Geometry.polygon_min_distance(point_fp(mx + nx * 0.05, mz + nz * 0.05), entry.footprint)
                assert.is_true(
                    inside < spacing,
                    string.format("just inside edge %d at (%.3f, %.3f) is %.3f away: accepted", k, mx, mz, inside)
                )
                assert.is_true(
                    outside >= spacing,
                    string.format("just outside edge %d at (%.3f, %.3f) is %.3f away: refused", k, mx, mz, outside)
                )
            end
        end
    end)

    it("the real validator refuses a drop just inside the long edge's ring and accepts one just outside", function()
        local entry = entry_for(RECT)
        State.terrain_pieces = { entry }
        local pts = ring_points(Placement._build_terrain_keepout_lines()[1])
        -- Where the ring crosses x = 0 above the long edge.
        local top = -math.huge
        for k = 1, #pts do
            local a, b = pts[k], pts[k % #pts + 1]
            if (a[1] <= 0 and b[1] >= 0) or (b[1] <= 0 and a[1] >= 0) then
                if a[1] ~= b[1] then
                    local t = (0 - a[1]) / (b[1] - a[1])
                    top = math.max(top, a[2] + t * (b[2] - a[2]))
                end
            end
        end
        assert.is_true(math.abs(top - 3.5) < 1e-3, "ring crosses x=0 at z=" .. top)
        local ok_in, why = Placement.validate_terrain_placement(point_fp(0, top - 0.05))
        assert.is_false(ok_in)
        assert.is_truthy(why and why:find("from Long", 1, true))
        assert.is_true((Placement.validate_terrain_placement(point_fp(0, top + 0.05))))
    end)

    it("inside the ring <=> refused, over a grid round the piece (away from a thin tolerance band)", function()
        local entry = entry_for(RECT)
        State.terrain_pieces = { entry }
        local ring = ring_points(Placement._build_terrain_keepout_lines()[1])
        local spacing = Placement.MIN_TERRAIN_SPACING
        local checked = 0
        for x = -10, 10, 0.25 do
            for z = -4.5, 4.5, 0.25 do
                local d = Geometry.polygon_min_distance(point_fp(x, z), entry.footprint)
                -- The tangent-segment corners circumscribe the arc by under a
                -- percent; skip that band, test everything else both ways.
                if math.abs(d - spacing) > 0.05 then
                    checked = checked + 1
                    local inside = Geometry.point_in_polygon({ x, z }, ring)
                    assert.are.equal(
                        d < spacing,
                        inside,
                        string.format("(%.2f, %.2f) is %.3f away but inside-ring=%s", x, z, d, tostring(inside))
                    )
                end
            end
        end
        assert.is_true(checked > 2000)
    end)

    it("when offset_polygon refuses, the true dilation is traced instead (S98 round 4, not a box)", function()
        local entry = entry_for(RECT)
        State.terrain_pieces = { entry }
        Geometry.offset_polygon = function()
            return nil
        end
        local lines = Placement._build_terrain_keepout_lines()
        assert.are.equal(1, #lines)
        local pts = ring_points(lines[1])
        assert.is_true(#pts > 12, "traced, not the 4 bbox corners: " .. #pts)
        local spacing = Placement.MIN_TERRAIN_SPACING
        for _, v in ipairs(pts) do
            local d = Geometry.polygon_min_distance(point_fp(v[1], v[2]), entry.footprint)
            assert.is_true(math.abs(d - spacing) < 0.03, string.format("(%.2f, %.2f) is %.3f away", v[1], v[2], d))
        end
    end)

    it("falls back to a bbox grown by the spacing (a superset) only when nothing can be traced either", function()
        -- Amended S98 round 4: the bbox was the fallback for any offset_polygon refusal; it is now the last resort.
        local entry = entry_for(RECT)
        State.terrain_pieces = { entry }
        Geometry.offset_polygon = function()
            return nil
        end
        Geometry.dilation_rings = function()
            return {}
        end
        local lines = Placement._build_terrain_keepout_lines()
        assert.are.equal(1, #lines)
        local pts = ring_points(lines[1])
        -- Exactly the four bbox corners (the real offset would round them).
        assert.are.equal(4, #pts)
        assert.are.same({ { -9, -3.5 }, { 9, -3.5 }, { 9, 3.5 }, { -9, 3.5 } }, pts)
    end)

    it("the husk-stage obstacle ring is the true region dilation by the husk base radius", function()
        -- Same helper, same defect: validate_husk_placement refuses a husk
        -- centre within HUSK_BASE_RADIUS of an obstacle region (rim-to-rim).
        State.placement.stage = "husks"
        State.husks = {}
        local poly = { { -6, -0.5 }, { 6, -0.5 }, { 6, 0.5 }, { -6, 0.5 } }
        State.terrain_pieces = {
            {
                guid = "t1",
                card_name = "Long",
                regions = { { kind = "tall", polygon = poly } },
                footprint = Geometry.make_footprint({ poly }, { 0, 0 }, 0),
            },
        }
        local lines = Placement._build_husk_keepout_lines()
        assert.are.equal(1, #lines)
        local r = Placement.HUSK_BASE_RADIUS
        local fp = Geometry.make_footprint({ poly }, { 0, 0 }, 0)
        for _, v in ipairs(ring_samples(ring_points(lines[1]))) do
            local d = Geometry.polygon_min_distance(point_fp(v[1], v[2]), fp)
            assert.is_true(d >= r - 1e-3, string.format("ring point (%.3f, %.3f) only %.3f away", v[1], v[2], d))
            -- S98 review m3: and not drawn too far out either (offset_polygon's
            -- weld tolerance and corner tangents add a few hundredths).
            assert.is_true(d <= r + 0.1, string.format("ring point (%.3f, %.3f) %.3f away", v[1], v[2], d))
        end
    end)
end)

-- S98 C: validate_terrain_placement measured ~10 ms a call live (polygon_min_distance
-- walks every edge pair, ~15 ms in MoonSharp even for pieces a board apart), so the
-- bot's last-piece search froze the game for seconds a frame. A pair whose bounding
-- boxes are already MIN_TERRAIN_SPACING apart cannot be closer than that: the box
-- gap is a lower bound on the edge distance. Skip the full measure for it.
describe("S98 C: the terrain validator skips the edge walk for a far piece", function()
    local function square(cx, cz, h)
        local poly = { { cx - h, cz - h }, { cx + h, cz - h }, { cx + h, cz + h }, { cx - h, cz + h } }
        return Geometry.make_footprint({ poly }, { cx, cz }, 0)
    end

    before_each(function()
        State.terrain_pieces = { { guid = "p1", card_name = "Placed", footprint = square(0, 0, 2) } }
    end)

    it("does not measure edges against a piece whose box is at least the spacing away", function()
        local real, calls = Geometry.polygon_min_distance, 0
        Geometry.polygon_min_distance = function(a, b)
            calls = calls + 1
            return real(a, b)
        end
        local ok = Placement.validate_terrain_placement(square(8, 0, 2))
        Geometry.polygon_min_distance = real
        assert.is_true(ok)
        assert.are.equal(0, calls)
    end)

    it("gives exactly the full measure's verdict everywhere (diagonal and edge-on approaches)", function()
        local placed = State.terrain_pieces[1].footprint
        for x = -9, 9, 0.25 do
            for z = -9, 9, 0.5 do
                local fp = square(x, z, 1.5)
                if Geometry.footprint_inside_rect(fp, Config.BATTLEFIELD_BOUNDS) then
                    local want = Geometry.polygon_min_distance(fp, placed) >= Placement.MIN_TERRAIN_SPACING
                    local got = Placement.validate_terrain_placement(fp)
                    if got ~= want then
                        -- a deployment-zone refusal is the only other reason
                        local _, why = Placement.validate_terrain_placement(fp)
                        assert.is_true(
                            want and why == "overlaps deployment zone",
                            string.format("(%.2f, %.2f) full=%s validator=%s", x, z, tostring(want), tostring(got))
                        )
                    end
                end
            end
        end
    end)
end)
