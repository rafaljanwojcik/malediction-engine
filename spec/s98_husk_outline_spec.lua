-- S98 round 4 (owner, on the setup preview's husk stage: "some of them are just plain rectangles, and they should
-- just be the unpassable outline"). The husk keep-out line around an authored obstacle region is the region grown by
-- the husk's base radius. Geometry.offset_polygon refuses hand-traced polygons with sharp jags (17 of the 69 authored
-- regions in card_database.json at table scale), and _dilated_ring then drew the region's BOUNDING BOX. It now traces
-- the true dilation -- every point HUSK_BASE_RADIUS from the region -- off a distance grid (Geometry.dilation_rings).
--
-- 2026-12-05 (owner: "it should be 1:1 where impassable parts are"): the husk stage no longer grows the region at all.
-- Every husk-stage line is where the new husk's BASE must stay outside: an obstacle region is drawn on its own edges,
-- a placed husk's ring at 10.4" (the 10.8" centre threshold less the new base). The validator is unchanged.
-- Geometry.dilation_rings stays: the terrain stage's 3" spacing ring still uses it (O0-O2, O5, O6).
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

-- Starcast Halls, texture variant 0, region 0 (tall), from data/card_database.json -- one of the regions drawn as a
-- rectangle in the owner's capture -- scaled to table inches (x8) and moved onto the board.
local RAW = {
    { 0.27667, 0.05502 },
    { 0.55222, 0.0 },
    { 0.79667, 0.1238 },
    { 0.94889, 0.29023 },
    { 0.99778, 0.57221 },
    { 0.94, 0.74966 },
    { 0.77444, 0.9381 },
    { 0.58222, 0.99312 },
    { 0.35889, 0.97662 },
    { 0.28889, 0.93673 },
    { 0.30222, 0.84457 },
    { 0.52444, 0.90784 },
    { 0.66556, 0.90784 },
    { 0.71, 0.88446 },
    { 0.68667, 0.84044 },
    { 0.55111, 0.83356 },
    { 0.57333, 0.77717 },
    { 0.46333, 0.69876 },
    { 0.43556, 0.5392 },
    { 0.46778, 0.37689 },
    { 0.57667, 0.27923 },
    { 0.65889, 0.14993 },
    { 0.54778, 0.11554 },
    { 0.53222, 0.1348 },
    { 0.46667, 0.10041 },
    { 0.28667, 0.16231 },
    { 0.27667, 0.0564 },
}
local POLY = {}
for i, v in ipairs(RAW) do
    POLY[i] = { 2 + v[1] * 8, -3 + v[2] * 8 }
end

local function seg_dist(px, pz, a, b)
    local dx, dz = b[1] - a[1], b[2] - a[2]
    local l2 = dx * dx + dz * dz
    local t = l2 > 0 and math.max(0, math.min(1, ((px - a[1]) * dx + (pz - a[2]) * dz) / l2)) or 0
    local qx, qz = a[1] + t * dx - px, a[2] + t * dz - pz
    return math.sqrt(qx * qx + qz * qz)
end
local function boundary_dist(p, poly)
    local best = math.huge
    for i = 1, #poly do
        best = math.min(best, seg_dist(p[1], p[2], poly[i], poly[i % #poly + 1]))
    end
    return best
end

local R = 0.4 -- Placement.HUSK_BASE_RADIUS

describe("S98 round 4: the husk keep-out around a hand-traced region is its outline, not a box", function()
    it("O0. precondition: offset_polygon refuses this real region (the box came from that refusal)", function()
        assert.are.equal(R, Placement.HUSK_BASE_RADIUS)
        assert.is_nil(Geometry.offset_polygon(POLY, R))
    end)

    it("O1. Geometry.dilation_rings traces it: every point is one radius from the region, outside it", function()
        local rings = Geometry.dilation_rings(POLY, R)
        assert.is_true(#rings >= 1)
        local n = 0
        for _, ring in ipairs(rings) do
            assert.is_true(#ring >= 12, "a traced curve, not a box: " .. #ring)
            for _, p in ipairs(ring) do
                n = n + 1
                local d = boundary_dist(p, POLY)
                assert.is_true(math.abs(d - R) < 0.03, string.format("point %.2f,%.2f is %.3f away", p[1], p[2], d))
                assert.is_false(Geometry.point_in_polygon(p, POLY))
            end
        end
        assert.is_true(n >= 40, "points " .. n)
    end)

    it("O2. ... and agrees with the validator's own test on both sides of the line", function()
        local fp = Geometry.make_footprint({ POLY }, { POLY[1][1], POLY[1][2] }, 0)
        for _, ring in ipairs(Geometry.dilation_rings(POLY, R)) do
            for _, p in ipairs(ring) do
                assert.is_false(Geometry.circle_overlaps_footprint(p, R - 0.05, fp), "a smaller husk here is legal")
                assert.is_true(Geometry.circle_overlaps_footprint(p, R + 0.05, fp), "a larger husk here is not")
            end
        end
    end)

    it("O3. Placement._build_husk_keepout_lines draws the region on its own edges (2026-12-05)", function()
        State.terrain_pieces = { { regions = { { kind = "tall", polygon = POLY } } } }
        State.husks = {}
        local lines = Placement._build_husk_keepout_lines()
        assert.are.equal(1, #lines)
        local pts = lines[1].points
        assert.are.equal(#POLY + 1, #pts, "the region's own vertices and the closing point")
        for i, v in ipairs(POLY) do
            assert.are.same({ v[1], v[2] }, { pts[i][1], pts[i][3] })
        end
        assert.are.same({ POLY[1][1], POLY[1][2] }, { pts[#pts][1], pts[#pts][3] })
    end)

    it("O4. a convex region is drawn on its own edges too", function()
        local sq = { { 0, 0 }, { 2, 0 }, { 2, 2 }, { 0, 2 } }
        State.terrain_pieces = { { regions = { { kind = "tall", polygon = sq } } } }
        State.husks = {}
        local lines = Placement._build_husk_keepout_lines()
        assert.are.equal(1, #lines)
        assert.are.equal(5, #lines[1].points)
        for i, v in ipairs(sq) do
            assert.are.same(v, { lines[1].points[i][1], lines[1].points[i][3] })
        end
    end)

    it("O4b. the validator agrees: a base just outside the drawn edge is legal, one crossing it is not", function()
        local sq = { { 0, 0 }, { 2, 0 }, { 2, 2 }, { 0, 2 } }
        local fp = Geometry.make_footprint({ sq }, { 1, 1 }, 0)
        assert.is_false(Geometry.circle_overlaps_footprint({ 2 + R + 0.05, 1 }, R, fp), "base 0.05 outside the line")
        assert.is_true(Geometry.circle_overlaps_footprint({ 2 + R - 0.05, 1 }, R, fp), "base 0.05 over the line")
    end)

    it('H1. a placed husk\'s ring is where the new husk\'s base must stay outside: 10.4"', function()
        State.terrain_pieces = {}
        State.husks = { h1 = { guid = "g1", position = { 0, 1, 0 } } }
        local lines = Placement._build_husk_keepout_lines()
        assert.are.equal(1, #lines)
        local want = Placement.husk_keepout_ring_radius()
        assert.is_near(10.4, want, 1e-9)
        assert.is_near(Placement.husk_min_center_distance(), want + Placement.HUSK_BASE_RADIUS, 1e-9)
        for _, p in ipairs(lines[1].points) do
            assert.is_near(want, math.sqrt(p[1] * p[1] + p[3] * p[3]), 1e-6)
        end
    end)

    it(
        "O6. where two walls nearly pinch the outline shut, every drawn segment stays outside the forbidden band",
        function()
            -- A comb turned 37 degrees to the grid, slots 0.90-0.98" wide (2r = 0.8"): the thin open channel left
            -- in each slot runs diagonally through the grid, so the zero contour crosses ~49 saddle cells, where the
            -- cell centre decides which corners connect. A wrong pairing draws a chord through forbidden ground.
            local comb = { { 0, 0 }, { 12, 0 }, { 12, 4 } }
            local x = 12
            for k = 0, 6 do
                local slot = 0.9 + 0.013 * k
                table.insert(comb, { x - 0.5, 4 })
                table.insert(comb, { x - 0.5, 1 })
                table.insert(comb, { x - 0.5 - slot, 1 })
                table.insert(comb, { x - 0.5 - slot, 4 })
                x = x - 0.5 - slot
            end
            table.insert(comb, { 0, 4 })
            local c, sn = math.cos(0.65), math.sin(0.65)
            for _, p in ipairs(comb) do
                p[1], p[2] = p[1] * c - p[2] * sn, p[1] * sn + p[2] * c
            end
            local rings = Geometry.dilation_rings(comb, R)
            local segs = 0
            for _, ring in ipairs(rings) do
                for i = 1, #ring do
                    local a, b = ring[i], ring[i % #ring + 1]
                    local m = { (a[1] + b[1]) / 2, (a[2] + b[2]) / 2 }
                    segs = segs + 1
                    local d = Geometry.point_in_polygon(m, comb) and 0 or boundary_dist(m, comb)
                    assert.is_true(
                        d > R - 0.06,
                        string.format("chord midpoint %.2f,%.2f only %.3f from the region", m[1], m[2], d)
                    )
                end
            end
            assert.is_true(segs > 100)
        end
    )

    it("O5. a degenerate polygon gives no rings, not an error", function()
        assert.are.same({}, Geometry.dilation_rings({ { 0, 0 }, { 1, 0 } }, R))
        assert.are.same({}, Geometry.dilation_rings(nil, R))
        assert.are.same({}, Geometry.dilation_rings(POLY, 0))
    end)
end)
