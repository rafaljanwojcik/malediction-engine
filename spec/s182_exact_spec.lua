-- S182 speed fixes (geometry, terrain, movement): EXACT, proved by differential fuzz against the pre-S182 code.
-- spec/s182_old_impl.lua holds the old bodies, extracted verbatim from the pre-S182 lua/ (only renamed: OG = the old
-- Geometry functions, OT = the old terrain region loops, OM = the old movement LoE trace and radius read). Every
-- example asks the new public function and the old one the same question on seeded inputs built from REAL terrain
-- (the regions of four mirrored games, the probed pieces of every seeker box) plus degenerate shapes (a vertex, an
-- edge's own line, zero length, NaN / inf / -0, radius 0, a concave L, collinear vertices, a sliver), and asserts the
-- same answer: the same boolean, the same blocking entry table, every number at %.17g.
--
--   X1  Geometry: point_in_footprint (point_in_polygon inlined), circle_overlaps_footprint (its edge half split out,
--       the point-to-segment square inlined), _segment_to_segment_distance_sq (Geometry._p2s4), and the two splits
--       (_segment_intersects_a_out, _circle_overlaps_c_out) against the stock pair where they are used.
--   X2  Terrain.circle_overlaps_region / segment_blocked_by_region / band_blocked_by_region: outside a query memo
--       (the split geometry), and inside one (the region index), every kind set and radius.
--   X3  Terrain.base_path_enters_terrain (several-polygon footprints) and Terrain.is_on_terrain (through the
--       inlined circle test).
--   X4  Movement.has_loe_to_base (the terrain fan) against the old trace; has_los_to_base's fan against its own
--       per-sample path (Movement.LOE_FAN off).
--   X5  Movement.find_move_path's shared predicate memo (Movement.PATH_SHARE) inside an open query memo: the same
--       path, inches, reason and search stats as each call alone, across a board change, a radius change, a
--       replaced predicate and a terrain change in between.
--   X6  Movement.base_radius_of (Bridge's cache hit inline): the same radius, and the same cache writes.
--   X7  The region index's invalidation: a piece added, the list replaced, a decision resolved, a footprint not yet
--       built, the memo closed.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local OLD = dofile("spec/s182_old_impl.lua")
local OG, OT, OM = OLD.OG, OLD.OT, OLD.OM
local GAMES = dofile("spec/fixtures/s178_terrain_regions.lua")
local BOXES = dofile("scripts/bot_match/terrain_fixture.lua")

local NaN = 0 / 0
local INF = math.huge

local function f17(v)
    if type(v) == "number" then
        return string.format("%.17g", v)
    end
    return tostring(v)
end

-- a small deterministic generator (no math.random: a shuffled run must see the same cases)
local function lcg(seed)
    local s = seed
    return function()
        s = (s * 1103515245 + 12345) % 2147483648
        return s / 2147483648
    end
end

---Both calls, under pcall: the same outcome (both throw, or the same returns at %.17g / by identity for tables).
local function same(tag, fa, fb)
    local ra = table.pack(pcall(fa))
    local rb = table.pack(pcall(fb))
    if ra[1] ~= rb[1] then
        error(
            string.format(
                "%s: old %s new %s (%s / %s)",
                tag,
                tostring(ra[1]),
                tostring(rb[1]),
                tostring(ra[2]),
                tostring(rb[2])
            )
        )
    end
    if not ra[1] then
        return "throw"
    end
    local n = math.max(ra.n, rb.n)
    for i = 2, n do
        local x, y = ra[i], rb[i]
        if type(x) == "table" or type(y) == "table" then
            if not rawequal(x, y) then
                error(string.format("%s: return %d differs (table identity)", tag, i - 1))
            end
        elseif f17(x) ~= f17(y) then
            error(string.format("%s: return %d old %s new %s", tag, i - 1, f17(x), f17(y)))
        end
    end
    return ra[2]
end

local function pieces_of(game)
    local out = {}
    for i, p in ipairs(GAMES[game]) do
        local regions = {}
        for j, r in ipairs(p.regions) do
            local poly = {}
            for k, v in ipairs(r.polygon) do
                poly[k] = { v[1], v[2] }
            end
            regions[j] = { kind = r.kind, polygon = poly }
        end
        out[i] = { name = p.name .. "#" .. i, card_name = p.name, regions = regions }
    end
    return out
end

---Footprints: every region of the four games, every probed piece of every seeker box (moved apart, several polygons
---each), and the degenerate shapes.
local function footprints()
    local out = {}
    for _, g in ipairs({ "E", "D", "A", "B" }) do
        for _, p in ipairs(GAMES[g]) do
            for _, r in ipairs(p.regions) do
                local poly = {}
                for k, v in ipairs(r.polygon) do
                    poly[k] = { v[1], v[2] }
                end
                out[#out + 1] = Geometry.make_footprint({ poly }, { poly[1][1], poly[1][2] }, 0)
            end
        end
    end
    local keys = {}
    for k in pairs(BOXES) do
        keys[#keys + 1] = k
    end
    table.sort(keys)
    for bi, k in ipairs(keys) do
        for pi, piece in ipairs(BOXES[k]) do
            local polys = {}
            local ox, oz = (bi % 5) * 6 - 12, pi * 4 - 10
            for _, poly in ipairs(piece.polygons or {}) do
                local pp = {}
                for _, v in ipairs(poly) do
                    pp[#pp + 1] = { v[1] + ox, v[2] + oz }
                end
                polys[#polys + 1] = pp
            end
            if #polys > 0 then
                out[#out + 1] = Geometry.make_footprint(polys, { ox, oz }, 0)
            end
        end
    end
    -- concave L, collinear vertices, a sliver, a repeated vertex, two polygons sharing an edge
    out[#out + 1] = Geometry.make_footprint(
        { { { 0, 0 }, { 4, 0 }, { 4, 1 }, { 1, 1 }, { 1, 4 }, { 0, 4 } } },
        { 0, 0 },
        0
    )
    out[#out + 1] = Geometry.make_footprint(
        { { { 0, 0 }, { 1, 0 }, { 2, 0 }, { 2, 2 }, { 1, 2 }, { 0, 2 } } },
        { 0, 0 },
        0
    )
    out[#out + 1] = Geometry.make_footprint({ { { 0, 0 }, { 5, 1e-9 }, { 10, 0 } } }, { 0, 0 }, 0)
    out[#out + 1] = Geometry.make_footprint({ { { 1, 1 }, { 1, 1 }, { 3, 1 }, { 3, 3 }, { 1, 3 } } }, { 1, 1 }, 0)
    out[#out + 1] = Geometry.make_footprint({
        { { 0, 0 }, { 2, 0 }, { 2, 2 }, { 0, 2 } },
        { { 2, 0 }, { 4, 0 }, { 4, 2 }, { 2, 2 } },
    }, { 0, 0 }, 0)
    return out
end

---Points around a footprint: its vertices, edge midpoints and extensions, random ones near and far, and the odd ones.
local function points_of(fp, rnd, n)
    local out = {}
    for _, poly in ipairs(fp.polygons) do
        local m = #poly
        for i = 1, m do
            local p, q = poly[i], poly[(i % m) + 1]
            out[#out + 1] = { p[1], p[2] }
            out[#out + 1] = { (p[1] + q[1]) / 2, (p[2] + q[2]) / 2 }
            out[#out + 1] = { q[1] + (q[1] - p[1]), q[2] + (q[2] - p[2]) }
        end
    end
    local b = fp.bounds
    for _ = 1, n do
        out[#out + 1] = {
            b.min_x + (b.max_x - b.min_x) * (rnd() * 1.6 - 0.3),
            b.min_z + (b.max_z - b.min_z) * (rnd() * 1.6 - 0.3),
        }
    end
    out[#out + 1] = { (rnd() - 0.5) * 60, (rnd() - 0.5) * 60 }
    out[#out + 1] = { NaN, b.min_z }
    out[#out + 1] = { b.min_x, INF }
    out[#out + 1] = { -0.0, -0.0 }
    return out
end

local RADII = { 0, -0.0, 1e-12, 0.4, 0.75, 1.15, 3, INF, NaN }

describe("S182 exactness: the optimised geometry, terrain and movement code against the pre-S182 code", function()
    local saved_scale

    before_each(function()
        _tts_mock.snapshot()
        State.init()
        saved_scale = Config.SCALE_FACTOR
        Movement.query_memo_close()
        Terrain._q_memo = nil
    end)
    after_each(function()
        Movement.query_memo_close()
        Terrain._q_memo = nil
        Movement.PATH_SHARE = true
        Movement.LOE_FAN = true
        Terrain.REGION_INDEX = true
        Terrain.FAN = true
        Config.SCALE_FACTOR = saved_scale
        _tts_mock.restore()
    end)

    it("X1. Geometry: the inlined and split functions answer as the old ones, on every footprint", function()
        local rnd = lcg(182)
        local cases, throws = 0, 0
        for fi, fp in ipairs(footprints()) do
            local pts = points_of(fp, rnd, 12)
            for pi, p in ipairs(pts) do
                local tag = "fp " .. fi .. " pt " .. pi
                if
                    same(tag .. " pif", function()
                        return OG.point_in_footprint(p, fp)
                    end, function()
                        return Geometry.point_in_footprint(p, fp)
                    end) == "throw"
                then
                    throws = throws + 1
                end
                local r = RADII[1 + (pi % #RADII)]
                same(tag .. " circle", function()
                    return OG.circle_overlaps_footprint(p, r, fp)
                end, function()
                    return Geometry.circle_overlaps_footprint(p, r, fp)
                end)
                -- the splits, where their callers use them: the centre known outside
                local ok_in, inside = pcall(OG.point_in_footprint, p, fp)
                if ok_in and not inside then
                    same(tag .. " circle_c_out", function()
                        return OG.circle_overlaps_footprint(p, r, fp)
                    end, function()
                        return Geometry._circle_overlaps_c_out(p, r, fp)
                    end)
                end
                local q = pts[1 + ((pi * 7) % #pts)]
                same(tag .. " seg", function()
                    return OG.segment_intersects_footprint(p, q, fp)
                end, function()
                    return Geometry.segment_intersects_footprint(p, q, fp)
                end)
                if ok_in and not inside then
                    same(tag .. " seg_a_out", function()
                        return OG.segment_intersects_footprint(p, q, fp)
                    end, function()
                        return Geometry._segment_intersects_a_out(p, q, fp, false)
                    end)
                    -- boxed: only where the caller's own box test (the same expressions) passed
                    local ok_b, pass = pcall(function()
                        local bb = fp.bounds
                        return not (
                            math.max(p[1], q[1]) < bb.min_x
                            or math.min(p[1], q[1]) > bb.max_x
                            or math.max(p[2], q[2]) < bb.min_z
                            or math.min(p[2], q[2]) > bb.max_z
                        )
                    end)
                    if ok_b and pass then
                        same(tag .. " seg_a_out boxed", function()
                            return OG.segment_intersects_footprint(p, q, fp)
                        end, function()
                            return Geometry._segment_intersects_a_out(p, q, fp, true)
                        end)
                    end
                end
                local poly = fp.polygons[1]
                local c, d = poly[1 + (pi % #poly)], poly[1 + ((pi + 1) % #poly)]
                same(tag .. " seg2seg", function()
                    return OG._segment_to_segment_distance_sq(p, q, c, d)
                end, function()
                    return Geometry._segment_to_segment_distance_sq(p, q, c, d)
                end)
                same(tag .. " p2s4", function()
                    return OG._point_to_segment_distance_sq(p, c, d),
                        OG._point_to_segment_distance_sq(q, c, d),
                        OG._point_to_segment_distance_sq(c, p, q),
                        OG._point_to_segment_distance_sq(d, p, q)
                end, function()
                    return Geometry._p2s4(p[1], p[2], q[1], q[2], c[1], c[2], d[1], d[2])
                end)
                cases = cases + 1
            end
        end
        assert.is_true(cases > 3000, "cases " .. cases)
    end)

    ---Segments over a game's regions (the S178 TM1 generator: random near a vertex, random across the board, and per
    ---region a vertex to a vertex, along an edge, its extension, through it, from its midpoint, zero length on a
    ---vertex and inside, starting / ending inside, a hair long, keyed positions).
    local function segments(pieces, rnd, n_random)
        local out, verts, polys = {}, {}, {}
        for _, e in ipairs(pieces) do
            for _, r in ipairs(e.regions) do
                polys[#polys + 1] = r.polygon
                for _, v in ipairs(r.polygon) do
                    verts[#verts + 1] = v
                end
            end
        end
        local function pick(t)
            return t[1 + math.floor(rnd() * #t)]
        end
        for _ = 1, n_random do
            local v, w = pick(verts), pick(verts)
            out[#out + 1] = {
                { v[1] + (rnd() - 0.5) * 6, 1.1, v[2] + (rnd() - 0.5) * 6 },
                { w[1] + (rnd() - 0.5) * 6, 1.1, w[2] + (rnd() - 0.5) * 6 },
            }
            out[#out + 1] =
                { { (rnd() - 0.5) * 60, 1.1, (rnd() - 0.5) * 60 }, { (rnd() - 0.5) * 60, 1.1, (rnd() - 0.5) * 60 } }
        end
        for _, poly in ipairs(polys) do
            local n = #poly
            local i = 1 + math.floor(rnd() * n)
            local p, q = poly[i], poly[(i % n) + 1]
            local f = poly[((i + 2) % n) + 1]
            local cx, cz = 0, 0
            for _, v in ipairs(poly) do
                cx, cz = cx + v[1] / n, cz + v[2] / n
            end
            local dx, dz = q[1] - p[1], q[2] - p[2]
            out[#out + 1] = { { p[1], 1, p[2] }, { f[1], 1, f[2] } }
            out[#out + 1] = { { p[1], 1, p[2] }, { q[1], 1, q[2] } }
            out[#out + 1] = { { q[1] + dx, 1, q[2] + dz }, { q[1] + 3 * dx, 1, q[2] + 3 * dz } }
            out[#out + 1] = { { p[1] - 2 * dx, 1, p[2] - 2 * dz }, { q[1] + 2 * dx, 1, q[2] + 2 * dz } }
            out[#out + 1] = { { (p[1] + q[1]) / 2, 1, (p[2] + q[2]) / 2 }, { cx + 9, 1, cz - 7 } }
            out[#out + 1] = { { p[1], 1, p[2] }, { p[1], 1, p[2] } }
            out[#out + 1] = { { cx, 1, cz }, { cx, 1, cz } }
            out[#out + 1] = { { cx, 1, cz }, { cx + 20, 1, cz + 3 } }
            out[#out + 1] = { { cx + 20, 1, cz + 3 }, { cx, 1, cz } }
            out[#out + 1] = { { p[1], 1, p[2] }, { p[1] + 1e-9, 1, p[2] } }
            out[#out + 1] = { { x = p[1] - dz, y = 1, z = p[2] + dx }, { x = q[1] + dz, y = 1, z = q[2] - dx } }
        end
        out[#out + 1] = { { NaN, 1, 0 }, { 3, 1, 3 } }
        out[#out + 1] = { { 1, 1, 1 }, { INF, 1, 2 } }
        out[#out + 1] = { { -0.0, 1, -0.0 }, { 2, 1, -0.0 } }
        return out
    end

    local KINDS = { { tall = true }, { short = true }, { tall = true, short = true }, {} }

    local function terrain_round(segs, tag)
        local cases = 0
        for si, seg in ipairs(segs) do
            for ki, kinds in ipairs(KINDS) do
                local r = RADII[1 + ((si + ki) % #RADII)]
                local t = tag .. " seg " .. si .. " kinds " .. ki .. " r " .. f17(r)
                same(t .. " circle", function()
                    return OT._circle_overlaps_region(seg[1], r, kinds)
                end, function()
                    return Terrain.circle_overlaps_region(seg[1], r, kinds)
                end)
                same(t .. " segment", function()
                    return OT._segment_blocked_by_region(seg[1], seg[2], kinds)
                end, function()
                    return Terrain.segment_blocked_by_region(seg[1], seg[2], kinds)
                end)
                same(t .. " band", function()
                    return OT._band_blocked_by_region(seg[1], seg[2], r, kinds)
                end, function()
                    return Terrain.band_blocked_by_region(seg[1], seg[2], r, kinds)
                end)
                cases = cases + 3
            end
        end
        return cases
    end

    it("X2. the three region questions: outside a query memo and inside one (the region index)", function()
        local cases, indexed = 0, 0
        for gi, game in ipairs({ "E", "D", "A", "B" }) do
            State.terrain_pieces = pieces_of(game)
            local segs = segments(State.terrain_pieces, lcg(40 + gi), 120)
            -- outside a memo (the first round also builds every region's footprint, old and new alike)
            cases = cases + terrain_round(segs, game .. " plain")
            assert.is_nil(Terrain._region_index())
            -- inside an open query memo: the index
            assert.is_true(Movement.query_memo_open())
            assert.is_table(Terrain._region_index())
            indexed = indexed + 1
            cases = cases + terrain_round(segs, game .. " indexed")
            Movement.query_memo_close()
        end
        assert.are.equal(4, indexed)
        assert.is_true(cases > 20000, "cases " .. cases)
    end)

    it("X2b. a replaced Geometry function is honoured (the old branches run, the answers are the old ones)", function()
        State.terrain_pieces = pieces_of("E")
        local segs = segments(State.terrain_pieces, lcg(77), 30)
        local real = Geometry.point_in_footprint
        Geometry.point_in_footprint = function(p, fp)
            return real(p, fp)
        end
        local ok, err = pcall(function()
            assert.is_false(Geometry._splits_ok())
            terrain_round(segs, "replaced pif")
            assert.is_true(Movement.query_memo_open())
            terrain_round(segs, "replaced pif indexed")
            Movement.query_memo_close()
        end)
        Geometry.point_in_footprint = real
        assert(ok, err)
    end)

    ---Pieces with whole-piece footprints of several polygons (the seeker boxes' probed pieces, moved apart).
    local function box_entries()
        local out = {}
        local keys = {}
        for k in pairs(BOXES) do
            keys[#keys + 1] = k
        end
        table.sort(keys)
        for bi, k in ipairs(keys) do
            for pi, piece in ipairs(BOXES[k]) do
                local polys = {}
                local ox, oz = (bi % 4) * 7 - 11, pi * 5 - 12
                for _, poly in ipairs(piece.polygons or {}) do
                    local pp = {}
                    for _, v in ipairs(poly) do
                        pp[#pp + 1] = { v[1] * 0.6 + ox, v[2] * 0.6 + oz }
                    end
                    polys[#polys + 1] = pp
                end
                if #polys > 0 then
                    out[#out + 1] = {
                        name = k .. "#" .. pi,
                        footprint = Geometry.make_footprint(polys, { ox, oz }, 0),
                        regions = {},
                    }
                end
            end
        end
        return out
    end

    it("X3. base_path_enters_terrain and is_on_terrain answer as the old ones", function()
        local entries = box_entries()
        State.terrain_pieces = entries
        local rnd = lcg(303)
        local cases = 0
        for ei, entry in ipairs(entries) do
            local b = entry.footprint.bounds
            for k = 1, 40 do
                local function pt()
                    return {
                        b.min_x + (b.max_x - b.min_x) * (rnd() * 1.8 - 0.4),
                        1,
                        b.min_z + (b.max_z - b.min_z) * (rnd() * 1.8 - 0.4),
                    }
                end
                local pa, pb = pt(), pt()
                if k == 1 then
                    pb = { pa[1], pa[2], pa[3] }
                elseif k == 2 then
                    pa = { NaN, 1, 0 }
                elseif k == 3 then
                    local v = entry.footprint.polygons[1][1]
                    pa = { v[1], 1, v[2] }
                end
                local r = RADII[1 + ((ei + k) % #RADII)]
                local t = "entry " .. ei .. " case " .. k
                same(t .. " enters", function()
                    return OT._base_path_enters_terrain(pa, pb, r, entry)
                end, function()
                    return Terrain.base_path_enters_terrain(pa, pb, r, entry)
                end)
                -- the unit's base read through base_radius_of: an override, or the 0.75" fallback
                State.units = { u = { position = pa, base_radius = (r == r and r > 0 and r < 10) and r or nil } }
                same(t .. " on", function()
                    return OT.is_on_terrain("u", entry)
                end, function()
                    return Terrain.is_on_terrain("u", entry)
                end)
                State.units = { u = { position = { x = pb[1], y = 1, z = pb[3] }, base_radius = 1.2 } }
                same(t .. " on keyed", function()
                    return OT.is_on_terrain("u", entry)
                end, function()
                    return Terrain.is_on_terrain("u", entry)
                end)
                cases = cases + 3
            end
        end
        -- a base exactly touching each side of the box (x - r == max_x and the like: the box test's own boundary)
        local sq = {
            name = "square",
            footprint = Geometry.make_footprint({ { { 0, 0 }, { 2, 0 }, { 2, 2 }, { 0, 2 } } }, { 0, 0 }, 0),
            regions = {},
        }
        for _, c in ipairs({ { 2.5, 1 }, { -0.5, 1 }, { 1, 2.5 }, { 1, -0.5 }, { 2.5, 2.5 }, { 2.25, 1 } }) do
            for _, r in ipairs({ 0.5, 0.25 }) do
                State.units = { u = { position = { c[1], 1, c[2] }, base_radius = r } }
                same("touch " .. c[1] .. "," .. c[2] .. " r " .. r, function()
                    return OT.is_on_terrain("u", sq)
                end, function()
                    return Terrain.is_on_terrain("u", sq)
                end)
            end
        end
        -- no position, no unit, no footprint
        State.units = { u = { base_radius = 1 } }
        assert.are.equal(OT.is_on_terrain("u", entries[1]), Terrain.is_on_terrain("u", entries[1]))
        assert.are.equal(OT.is_on_terrain("nope", entries[1]), Terrain.is_on_terrain("nope", entries[1]))
        assert.are.equal(OT.is_on_terrain("u", { regions = {} }), Terrain.is_on_terrain("u", { regions = {} }))
        assert.is_true(cases > 1000, "cases " .. cases)
    end)

    local function trace_same(tag, a, b)
        if a.clear ~= b.clear then
            error(tag .. ": clear old " .. tostring(a.clear) .. " new " .. tostring(b.clear))
        end
        local va, vb = a.via, b.via
        if (va == nil) ~= (vb == nil) or (va and (f17(va[1]) ~= f17(vb[1]) or f17(va[2]) ~= f17(vb[2]))) then
            error(tag .. ": via differs")
        end
        if #a.blockers ~= #b.blockers then
            error(tag .. ": blockers " .. #a.blockers .. " vs " .. #b.blockers)
        end
        for i = 1, #a.blockers do
            local x, y = a.blockers[i], b.blockers[i]
            -- a model blocker is a record made per call ({kind, id, name}); a terrain blocker is the entry itself
            local rec = type(x) == "table" and (x.kind == "unit" or x.kind == "husk")
            if rec then
                if not (type(y) == "table" and x.kind == y.kind and x.id == y.id and x.name == y.name) then
                    error(tag .. ": blocker " .. i .. " differs")
                end
            elseif not rawequal(x, y) then
                error(tag .. ": blocker " .. i .. " differs")
            end
        end
    end

    it(
        "X4. has_loe_to_base (the terrain fan) answers as the old trace; has_los_to_base's fan as its own path",
        function()
            local cases, fanned, cleared_by_rim = 0, 0, 0
            for gi, game in ipairs({ "E", "D", "A", "B" }) do
                State.terrain_pieces = pieces_of(game)
                local segs = segments(State.terrain_pieces, lcg(500 + gi), 120)
                State.units = {
                    m1 = { position = { 0.5, 1, 0.5 }, base_radius = 0.9, owner = "player1" },
                    m2 = { position = { -3, 1, 2 }, base_radius = 1.1, owner = "player2" },
                }
                for si, seg in ipairs(segs) do
                    local r = ({ 0.75, 1.15, 2.5, 0, -1, NaN, 0.3 })[1 + (si % 7)]
                    local old = OM.has_loe_to_base(seg[1], seg[2], r)
                    local new = Movement.has_loe_to_base(seg[1], seg[2], r)
                    trace_same(game .. " loe " .. si, old, new)
                    if old.via then
                        cleared_by_rim = cleared_by_rim + 1
                    end
                    local fan = (type(seg[1][1]) == "number" or seg[1].x)
                        and Terrain._fan_new(seg[1], seg[2][1] or seg[2].x, seg[2][3] or seg[2].z, 0.5, { tall = true })
                    if fan then
                        fanned = fanned + 1
                    end
                    Movement.LOE_FAN = false
                    local los_old = Movement.has_los_to_base(seg[1], seg[2], r, {})
                    Movement.LOE_FAN = true
                    local los_new = Movement.has_los_to_base(seg[1], seg[2], r, {})
                    trace_same(game .. " los " .. si, los_old, los_new)
                    cases = cases + 2
                end
            end
            assert.is_true(fanned > 100, "fanned " .. fanned)
            assert.is_true(cleared_by_rim > 10, "rim clears " .. cleared_by_rim)
            assert.is_true(cases > 1500, "cases " .. cases)
        end
    )

    local function path_key(res, why)
        local parts = { tostring(why) }
        if res then
            parts[#parts + 1] = f17(res.path_inches) .. "/" .. tostring(res.hazard_free)
            for _, p in ipairs(res.path) do
                parts[#parts + 1] = f17(p[1]) .. "," .. f17(p[2]) .. "," .. f17(p[3])
            end
        end
        local st = Movement._last_path_stats
        parts[#parts + 1] = string.format(
            "exp=%s cap=%s passes=%s lat=%s",
            tostring(st.expansions),
            tostring(st.cap_hit),
            tostring(st.passes),
            f17(st.lattice_inches)
        )
        return table.concat(parts, ";")
    end

    it("X5. find_move_path's shared predicate memo: every call answers as it does alone", function()
        State.terrain_pieces = pieces_of("E")
        local rnd = lcg(905)
        State.units = {
            mover = { position = { -6, 1, -6 }, base_radius = 0.8, owner = "player1", stats = { spd = 8 } },
            other = { position = { -4, 1, -3 }, base_radius = 1.0, owner = "player2", stats = { spd = 5 } },
            third = { position = { -2, 1, -7 }, base_radius = 0.6, owner = "player2", stats = { spd = 5 } },
        }
        State.husks = { h1 = { position = { -5, 1, -1 }, active = true } }
        local dests = {}
        for i = 1, 40 do
            dests[i] = { -6 + (rnd() - 0.5) * 16, 1, -6 + (rnd() - 0.5) * 16 }
        end
        local function ask(i, opts)
            Movement.PATH_SHARE = false
            local fa, wa = Movement.find_move_path("mover", dests[i], opts)
            local ka = path_key(fa, wa)
            Movement.PATH_SHARE = true
            local fb, wb = Movement.find_move_path("mover", dests[i], opts)
            local kb = path_key(fb, wb)
            if ka ~= kb then
                error("dest " .. i .. ":\n alone  " .. ka .. "\n shared " .. kb)
            end
            return fa ~= nil
        end
        assert.is_true(Movement.query_memo_open())
        local found = 0
        for round = 1, 2 do
            for i = 1, #dests do
                if ask(i, { max_inches = 8, skip_chord = (i % 2 == 0) }) then
                    found = found + 1
                end
            end
            assert.is_true(#(Movement._query_memo.path or {}) >= 1, "round " .. round)
        end
        -- another unit moves (the memo drops every slot), a radius changes (a new environment), a predicate is
        -- replaced (a new environment), a piece is added (the terrain list grows)
        State.units.other.position = { -5, 1, -4 }
        for i = 1, 10 do
            ask(i, { max_inches = 8 })
        end
        State.units.third.base_radius = 1.4
        for i = 1, 10 do
            ask(i, { max_inches = 8 })
        end
        local real_loe = Movement.has_loe
        Movement.has_loe = function(a, b, x)
            local r = real_loe(a, b, x)
            if a[1] < -7 then
                return { clear = false, blockers = {} }
            end
            return r
        end
        local ok, err = pcall(function()
            for i = 1, 10 do
                ask(i, { max_inches = 8 })
            end
        end)
        Movement.has_loe = real_loe
        assert(ok, err)
        -- a position whose [1] / [3] the sweeps read but the board snapshot (which reads .x first) does not see
        State.units.other.position = { -4, 1, -3, x = -4, z = -3 }
        for i = 1, 10 do
            ask(i, { max_inches = 8 })
        end
        State.units.other.position[1] = -6.5
        for i = 1, 10 do
            ask(i, { max_inches = 8 })
        end
        State.units.other.position[3] = -7.5
        for i = 1, 10 do
            ask(i, { max_inches = 8 })
        end
        -- the husk excluded in one call and not in the next (the exclude set is part of the environment)
        for i = 1, 10 do
            ask(i, { max_inches = 8, exclude = (i % 2 == 0) and { h1 = true } or nil })
        end
        State.husks.h1.position = { -6, 1, -4.5 }
        for i = 1, 10 do
            ask(i, { max_inches = 8, exclude = (i % 2 == 1) and { h1 = true } or nil })
        end
        table.insert(State.terrain_pieces, {
            name = "added",
            regions = { { kind = "tall", polygon = { { -5, -5 }, { -4, -5 }, { -4, -4 }, { -5, -4 } } } },
        })
        for i = 1, 10 do
            ask(i, { max_inches = 8 })
        end
        Movement.query_memo_close()
        assert.is_true(found > 10, "found " .. found)
    end)

    it("X6. base_radius_of: the same radius and the same Bridge cache writes", function()
        local cache = Bridge._base_radius_cache
        local saved = {}
        for k, v in pairs(cache) do
            saved[k] = v
        end
        local entities = {
            "nope",
            nil,
            {},
            { base_radius = 1.3 },
            { base_radius = 0 },
            { base_radius = -2 },
            { base_radius = "1" },
            { guid = "" },
            { guid = "g_cached" },
            { guid = "g_neg" },
            { guid = "g_str" },
            { guid = "g_zero" },
            { guid = "g_missing" },
            { guid = "g_cached", base_radius = 0.5 },
        }
        local function run(fn)
            for k in pairs(cache) do
                cache[k] = nil
            end
            cache.g_cached, cache.g_neg, cache.g_str, cache.g_zero = 1.21, -1, "x", 0
            local out = {}
            for i = 1, #entities + 1 do
                out[#out + 1] = f17(fn(entities[i]))
                out[#out + 1] = f17(fn(entities[i], 0.25))
            end
            local ks = {}
            for k, v in pairs(cache) do
                ks[#ks + 1] = tostring(k) .. "=" .. f17(v)
            end
            table.sort(ks)
            return table.concat(out, " ") .. " | " .. table.concat(ks, ",")
        end
        State.units = { u1 = { guid = "g_cached" } }
        entities[1] = "u1"
        local a = run(OM.base_radius_of)
        local b = run(Movement.base_radius_of)
        for k in pairs(cache) do
            cache[k] = nil
        end
        for k, v in pairs(saved) do
            cache[k] = v
        end
        assert.are.equal(a, b)
    end)

    it("X7. the region index: rebuilt when the terrain list, its length or the decision count moves", function()
        State.terrain_pieces = pieces_of("D")
        local segs = segments(State.terrain_pieces, lcg(71), 20)
        terrain_round(segs, "warm") -- builds every footprint
        assert.is_true(Movement.query_memo_open())
        local ix = Terrain._region_index()
        assert.is_table(ix)
        assert.are.equal(ix, Terrain._region_index())
        -- a piece added: a new index that sees it (and the answers stay the old ones)
        local added = {
            name = "added",
            regions = { { kind = "tall", polygon = { { -1, -1 }, { 1, -1 }, { 1, 1 }, { -1, 1 } } } },
        }
        table.insert(State.terrain_pieces, added)
        -- its footprint is not built yet: no index until a loop builds it (the old loop does, first)
        assert.is_nil(Terrain._region_index())
        local blocked, entry = Terrain.segment_blocked_by_region({ -3, 1, 0 }, { 3, 1, 0 }, { tall = true })
        local ob, oe = OT._segment_blocked_by_region({ -3, 1, 0 }, { 3, 1, 0 }, { tall = true })
        assert.are.equal(ob, blocked)
        assert.are.equal(oe, entry)
        -- (that loop may stop at an earlier blocker before reaching it: build it as a later loop would)
        assert.is_table(Terrain._ensure_region_footprint(added.regions[1]))
        -- the stamp is unchanged, so the not-ok index stands until it moves; a resolved decision moves it
        assert.is_nil(Terrain._region_index())
        State._decision_resolve_count = (State._decision_resolve_count or 0) + 1
        local ix2 = Terrain._region_index()
        assert.is_table(ix2)
        assert.are_not.equal(ix, ix2)
        terrain_round(segs, "after add")
        -- the list replaced
        State.terrain_pieces = pieces_of("A")
        terrain_round(segments(State.terrain_pieces, lcg(72), 5), "warm A")
        State._decision_resolve_count = State._decision_resolve_count + 1
        local ix3 = Terrain._region_index()
        assert.is_table(ix3)
        assert.are.equal(State.terrain_pieces, ix3.tp)
        terrain_round(segments(State.terrain_pieces, lcg(73), 40), "replaced")
        Movement.query_memo_close()
        assert.is_nil(Terrain._region_index())
        -- the switch off: never an index
        Terrain.REGION_INDEX = false
        assert.is_true(Movement.query_memo_open())
        assert.is_nil(Terrain._region_index())
    end)
end)
