-- S178 speed fixes: Geometry.segment_intersects_footprint's edge loop with the crossing test inlined and cut short
-- (the second pair of orientations is computed only when the first pair straddles; the expressions are the old
-- ones, operand for operand). A pure speedup: the old function is kept HERE (copied as it stood) and every example
-- compares the two, bit for bit, on real footprints: the regions of four mirrored games and the probed pieces of
-- every seeker box (several polygons per piece), with random segments and the degenerate ones (through a vertex,
-- along an edge, on an edge's own extension, ending on an edge, zero length, NaN).
--
-- Not done, and why (measured, game E decision 164): a per-POLYGON box reject. Every region footprint there is one
-- polygon whose box IS fp.bounds, which the function already rejects on (and its callers too, S101), so it skips
-- nothing; and on a several-polygon footprint it is not exact: the strict float test can call two collinear,
-- box-disjoint segments crossing (rounding), so a box skip could change such an answer (GX3 shows the float test
-- doing that).

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local GAMES = dofile("spec/fixtures/s178_terrain_regions.lua")
local BOXES = dofile("scripts/bot_match/terrain_fixture.lua")

-- the function as it stood before the S178 speed fix (with its helper)
local function old_ccw(p, q, r)
    return (q[1] - p[1]) * (r[2] - p[2]) - (q[2] - p[2]) * (r[1] - p[1])
end
local function old_segments_intersect(a, b, c, d)
    local d1 = old_ccw(c, d, a)
    local d2 = old_ccw(c, d, b)
    local d3 = old_ccw(a, b, c)
    local d4 = old_ccw(a, b, d)
    if ((d1 > 0 and d2 < 0) or (d1 < 0 and d2 > 0)) and ((d3 > 0 and d4 < 0) or (d3 < 0 and d4 > 0)) then
        return true
    end
    return false
end
local function old_segment_intersects_footprint(a, b, fp)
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
    for _, poly in ipairs(fp.polygons) do
        local n = #poly
        for i = 1, n do
            local j = (i % n) + 1
            if old_segments_intersect(a, b, poly[i], poly[j]) then
                return true
            end
        end
    end
    return false
end

local function lcg(seed)
    local s = seed
    return function()
        s = (s * 1103515245 + 12345) % 2147483648
        return s / 2147483648
    end
end

---Every footprint: each region of the four games (one polygon each) and each seeker-box piece (its probed polygons,
---several for some pieces), shifted onto the board.
local function footprints()
    local out = {}
    for _, g in pairs(GAMES) do
        for _, p in ipairs(g) do
            for _, r in ipairs(p.regions) do
                out[#out + 1] = Geometry.make_footprint({ r.polygon }, { r.polygon[1][1], r.polygon[1][2] }, 0)
            end
        end
    end
    local multi = 0
    for _, pieces in pairs(BOXES) do
        for i, piece in ipairs(pieces) do
            local polys = {}
            for k, poly in ipairs(piece.polygons) do
                local q = {}
                for v, xz in ipairs(poly) do
                    q[v] = { xz[1] + 3 * i, xz[2] - 2 * i }
                end
                polys[k] = q
            end
            if #polys > 1 then
                multi = multi + 1
            end
            out[#out + 1] = Geometry.make_footprint(polys, { 3 * i, -2 * i }, 0)
        end
    end
    return out, multi
end

local function segments_for(fp, rnd, n_random)
    local out = {}
    local b = fp.bounds
    local w, h = b.max_x - b.min_x, b.max_z - b.min_z
    for _ = 1, n_random do
        out[#out + 1] = {
            { b.min_x - w + rnd() * 3 * w, b.min_z - h + rnd() * 3 * h },
            { b.min_x - w + rnd() * 3 * w, b.min_z - h + rnd() * 3 * h },
        }
    end
    for _, poly in ipairs(fp.polygons) do
        local n = #poly
        for i = 1, n do
            local p, q = poly[i], poly[(i % n) + 1]
            local r = poly[((i + 1) % n) + 1]
            local dx, dz = q[1] - p[1], q[2] - p[2]
            out[#out + 1] = { { p[1], p[2] }, { r[1], r[2] } } -- vertex to vertex
            out[#out + 1] = { { p[1], p[2] }, { q[1], q[2] } } -- along the edge
            out[#out + 1] = { { q[1] + dx, q[2] + dz }, { q[1] + 4 * dx, q[2] + 4 * dz } } -- the edge's extension
            out[#out + 1] = { { p[1] - dx, p[2] - dz }, { q[1] + dx, q[2] + dz } } -- over the edge, collinear
            local mid = { (p[1] + q[1]) / 2, (p[2] + q[2]) / 2 }
            out[#out + 1] = { mid, { p[1] - dz * 5, p[2] + dx * 5 } } -- from the edge
            out[#out + 1] = { { p[1] + dz * 5, p[2] - dx * 5 }, { mid[1], mid[2] } } -- to the edge
            out[#out + 1] = { { p[1] - dz, p[2] + dx }, { p[1] + dz, p[2] - dx } } -- across a corner
            out[#out + 1] = { { p[1], p[2] }, { p[1], p[2] } } -- zero length on a vertex
            out[#out + 1] = { { p[1] + dz * 3, p[2] - dx * 3 }, { p[1] + dz * 3, p[2] - dx * 3 } } -- zero length off it
            out[#out + 1] = { { p[1] - dz * 2 + dx * 0.5, p[2] + dx * 2 + dz * 0.5 }, { q[1] + dz * 2, q[2] - dx * 2 } }
        end
    end
    return out
end

describe("S178 Geometry.segment_intersects_footprint: the inlined edge loop", function()
    it("GX1. new = old on every segment of every real footprint (random and degenerate)", function()
        local fps, multi = footprints()
        assert.is_true(#fps > 150, "footprints " .. #fps)
        assert.is_true(multi >= 5, "several-polygon pieces " .. multi)
        local rnd = lcg(178)
        local cases, yes, no = 0, 0, 0
        for fi, fp in ipairs(fps) do
            for si, s in ipairs(segments_for(fp, rnd, 200)) do
                for dir = 1, 2 do
                    local a, b = s[1], s[2]
                    if dir == 2 then
                        a, b = b, a
                    end
                    local want = old_segment_intersects_footprint(a, b, fp)
                    local got = Geometry.segment_intersects_footprint(a, b, fp)
                    cases = cases + 1
                    if want ~= got then
                        error(
                            string.format(
                                "footprint %d segment %d dir %d: (%.17g,%.17g)-(%.17g,%.17g) old %s new %s",
                                fi,
                                si,
                                dir,
                                a[1],
                                a[2],
                                b[1],
                                b[2],
                                tostring(want),
                                tostring(got)
                            )
                        )
                    end
                    if want then
                        yes = yes + 1
                    else
                        no = no + 1
                    end
                end
            end
        end
        assert.is_true(cases > 100000, "cases " .. cases)
        assert.is_true(yes > 10000 and no > 10000, "yes " .. yes .. " no " .. no)
    end)

    it("GX2. the edge loop itself (endpoints outside the polygons, so the inside test cannot answer first)", function()
        -- segments from far outside, aimed through vertices and along edges: only the edge loop decides these
        local fps = footprints()
        local rnd = lcg(7)
        local cases, yes = 0, 0
        for _, fp in ipairs(fps) do
            for _, poly in ipairs(fp.polygons) do
                local n = #poly
                for i = 1, n do
                    local p, q = poly[i], poly[(i % n) + 1]
                    local k = 20 + rnd() * 10
                    for _, t in ipairs({ 0, 0.5, 1, rnd() }) do
                        local x, z = p[1] + (q[1] - p[1]) * t, p[2] + (q[2] - p[2]) * t
                        local ang = rnd() * 2 * math.pi
                        local a = { x + math.cos(ang) * k, z + math.sin(ang) * k }
                        local b = { x - math.cos(ang) * k, z - math.sin(ang) * k }
                        if not Geometry.point_in_footprint(a, fp) and not Geometry.point_in_footprint(b, fp) then
                            local want = old_segment_intersects_footprint(a, b, fp)
                            assert.equals(want, Geometry.segment_intersects_footprint(a, b, fp))
                            cases = cases + 1
                            if want then
                                yes = yes + 1
                            end
                        end
                    end
                end
            end
        end
        assert.is_true(cases > 5000 and yes > 1000, "cases " .. cases .. " yes " .. yes)
    end)

    it("GX3. the float test's collinear rounding is kept as it was (why a box skip would not be exact)", function()
        -- two segments on one line, their boxes apart: the old strict test reads them crossing (rounding)
        local a, b = { -28.459784163889314, -58.619598663239636 }, { -21.45477327445367, -39.71168124140282 }
        local c, d = { 24.463600669079618, 84.23114145694973 }, { -7.743167824386873, -2.7013314128734685 }
        assert.is_true(old_segments_intersect(a, b, c, d))
        assert.is_true(Geometry._segments_intersect(a, b, c, d))
        -- as one edge of a footprint whose box covers the segment, the new loop gives the same (true) answer
        local fp = Geometry.make_footprint({ { c, d, { -7.743167824386873, 200 } } }, { c[1], c[2] }, 0)
        assert.is_true(old_segment_intersects_footprint(a, b, fp) == Geometry.segment_intersects_footprint(a, b, fp))
    end)

    it("GX4. NaN coordinates and a replaced _segments_intersect are honoured as before", function()
        local fps = footprints()
        local fp = fps[1]
        local nan = 0 / 0
        local c = fp.polygons[1][1]
        for _, s in ipairs({
            { { nan, 0 }, { c[1], c[2] } },
            { { c[1] - 5, c[2] }, { c[1] + 5, nan } },
        }) do
            assert.equals(
                old_segment_intersects_footprint(s[1], s[2], fp),
                Geometry.segment_intersects_footprint(s[1], s[2], fp)
            )
        end
        -- a stand-in for the crossing test is still the one asked
        local real = Geometry._segments_intersect
        local asked = 0
        Geometry._segments_intersect = function(...)
            asked = asked + 1
            return real(...)
        end
        local p, q = fp.polygons[1][1], fp.polygons[1][2]
        local mx, mz = (p[1] + q[1]) / 2, (p[2] + q[2]) / 2
        local dx, dz = q[1] - p[1], q[2] - p[2]
        Geometry.segment_intersects_footprint({ mx - dz * 30, mz + dx * 30 }, { mx + dz * 30, mz - dx * 30 }, fp)
        Geometry._segments_intersect = real
        assert.is_true(asked > 0)
    end)

    it("GX5. _segments_intersect (cut short too) = the old one", function()
        local rnd = lcg(99)
        for _ = 1, 20000 do
            local pts = {}
            for i = 1, 4 do
                pts[i] = { math.floor(rnd() * 8) - 4 + (rnd() < 0.5 and 0 or rnd()), math.floor(rnd() * 8) - 4 }
            end
            assert.equals(
                old_segments_intersect(pts[1], pts[2], pts[3], pts[4]),
                Geometry._segments_intersect(pts[1], pts[2], pts[3], pts[4])
            )
        end
    end)
end)
