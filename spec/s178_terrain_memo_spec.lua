-- S178 speed fixes (the agent view's cost: the slowest bridge-side build, game E decision 164, spends 89% in the
-- view's move plans -> route -> exposure -> line-of-effect and band checks of each move segment against every terrain
-- region). Terrain.QUERY_MEMO: inside ONE view build (an AgentView entry: view, query, rows, payload) the three terrain
-- questions -- segment_blocked_by_region (the LoS/LoE centre line), band_blocked_by_region (the base swept along a
-- path) and circle_overlaps_region (a base at a point) -- are kept under everything their answer reads: both
-- endpoints (as Movement.xz_point reads them, every digit), the radius, the set of region kinds, and the terrain
-- state (the terrain list's identity and length, the decision resolve count, the inch scale). They read no unit, so
-- a probe that moves a unit inside the build does not change them. A pure speedup: every example compares the memo
-- with the function asked fresh.
--
--   TM1  differential over the real regions of four mirrored games: random and degenerate segments, every kind set
--        and radius, asked fresh, then through the memo twice (a miss, then a hit): the same answer and the same
--        blocking entry every time.
--   TM2  per term of the key: a pair of questions differing in ONE term whose fresh answers differ gets both answers
--        right through the memo (a key that dropped that term would hand the first answer to the second).
--   TM3  the terrain state is part of the key: a replaced terrain list, a piece removed, a resolved decision (with a
--        region moved in place), the inch scale.
--   TM4  a position that is not a pair of finite numbers is never kept (the function answers, as before).
--   TM5  the memo lives inside one build: on during it, gone after it, and a memo left by a build cut short is
--        replaced at the next entry.
--   TM6  the view reads the same with the memo and with the switch off.
--   TM7  base_path_enters_terrain (the Hazardous "entering" read of a path segment, the fourth terrain question the
--        view's routes ask: game E decision 164, 467,264 asks, 120,996 distinct) under the same memo, keyed also by
--        the entry and its footprint table.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local GAMES = dofile("spec/fixtures/s178_terrain_regions.lua")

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
        out[i] = { name = p.name .. "#" .. i, regions = regions }
    end
    return out
end

-- a small deterministic generator (no math.random: a shuffled run must see the same cases)
local function lcg(seed)
    local s = seed
    return function()
        s = (s * 1103515245 + 12345) % 2147483648
        return s / 2147483648
    end
end

local KINDS = {
    { tall = true },
    { short = true },
    { tall = true, short = true },
}
local RADII = { 0, 0.5, 0.75, 1.0, 1.5 }

---Segments over a game's regions: random near a vertex, random across the board, and the degenerate shapes (a vertex
---to a vertex, along an edge, an edge's own extension beyond it -- the collinear case --, an edge midpoint, zero
---length, starting inside).
local function segments(pieces, rnd, n_random)
    local out = {}
    local verts = {}
    local polys = {}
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
        local v = pick(verts)
        local w = pick(verts)
        local a = { v[1] + (rnd() - 0.5) * 6, 1.1, v[2] + (rnd() - 0.5) * 6 }
        local b = { w[1] + (rnd() - 0.5) * 6, 1.1, w[2] + (rnd() - 0.5) * 6 }
        out[#out + 1] = { a, b }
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
        out[#out + 1] = { { p[1], 1, p[2] }, { f[1], 1, f[2] } } -- vertex to vertex (a chord or an edge)
        out[#out + 1] = { { p[1], 1, p[2] }, { q[1], 1, q[2] } } -- along an edge
        out[#out + 1] = { { q[1] + dx, 1, q[2] + dz }, { q[1] + 3 * dx, 1, q[2] + 3 * dz } } -- the edge's extension
        out[#out + 1] = { { p[1] - 2 * dx, 1, p[2] - 2 * dz }, { q[1] + 2 * dx, 1, q[2] + 2 * dz } } -- through the edge
        out[#out + 1] = { { (p[1] + q[1]) / 2, 1, (p[2] + q[2]) / 2 }, { cx + 9, 1, cz - 7 } } -- from an edge midpoint
        out[#out + 1] = { { p[1], 1, p[2] }, { p[1], 1, p[2] } } -- zero length, on a vertex
        out[#out + 1] = { { cx, 1, cz }, { cx, 1, cz } } -- zero length, inside
        out[#out + 1] = { { cx, 1, cz }, { cx + 20, 1, cz + 3 } } -- starting inside
        out[#out + 1] = { { cx + 20, 1, cz + 3 }, { cx, 1, cz } } -- ending inside
        out[#out + 1] = { { p[1], 1, p[2] }, { p[1] + 1e-9, 1, p[2] } } -- a hair long
        -- keyed positions (a getPosition() shape) reach the same answer
        out[#out + 1] = { { x = p[1] - dz, y = 1, z = p[2] + dx }, { x = q[1] + dz, y = 1, z = q[2] - dx } }
    end
    return out
end

local FNS = { "segment_blocked_by_region", "band_blocked_by_region", "circle_overlaps_region" }

---The question `fn` asks of (seg, kinds, radius), as a call.
local function ask(fn, seg, kinds, radius)
    if fn == "segment_blocked_by_region" then
        return Terrain.segment_blocked_by_region(seg[1], seg[2], kinds)
    elseif fn == "band_blocked_by_region" then
        return Terrain.band_blocked_by_region(seg[1], seg[2], radius, kinds)
    end
    return Terrain.circle_overlaps_region(seg[1], radius, kinds)
end

local function fresh(fn, seg, kinds, radius)
    local m = Terrain._q_memo
    Terrain._q_memo = nil
    -- the memo is put back even when the question throws (TM4 asks some that do)
    local ok, a, b = pcall(ask, fn, seg, kinds, radius)
    Terrain._q_memo = m
    if not ok then
        error(a, 0)
    end
    return a, b
end

describe("S178 Terrain.QUERY_MEMO: the per-build memo of the terrain questions", function()
    local saved_scale

    before_each(function()
        _tts_mock.snapshot()
        State.init()
        Terrain.QUERY_MEMO = true
        Terrain._q_memo = nil
        saved_scale = Config.SCALE_FACTOR
    end)
    after_each(function()
        Terrain._q_memo = nil
        Terrain.QUERY_MEMO = true
        Config.SCALE_FACTOR = saved_scale
        _tts_mock.restore()
    end)

    it(
        "TM1. differential: four games' real regions, every kind set and radius, fresh = first ask = second ask",
        function()
            local cases, hits, blocked, clear = 0, 0, {}, {}
            for gi, game in ipairs({ "E", "D", "A", "B" }) do
                State.terrain_pieces = pieces_of(game)
                local segs = segments(State.terrain_pieces, lcg(17 + gi), 150)
                Terrain.query_memo_begin()
                local m = Terrain._q_memo
                assert.is_table(m)
                for round = 1, 2 do
                    for si, seg in ipairs(segs) do
                        for _, fn in ipairs(FNS) do
                            for ki, kinds in ipairs(KINDS) do
                                -- one radius per (segment, kind) for the radius readers, in turn
                                local radius = RADII[1 + ((si + ki) % #RADII)]
                                local f1, f2 = fresh(fn, seg, kinds, radius)
                                local m1, m2 = ask(fn, seg, kinds, radius)
                                cases = cases + 1
                                if f1 ~= m1 or not rawequal(f2, m2) then
                                    error(
                                        string.format(
                                            "%s game %s seg %d kinds %d r %s round %d: fresh %s/%s memo %s/%s",
                                            fn,
                                            game,
                                            si,
                                            ki,
                                            tostring(radius),
                                            round,
                                            tostring(f1),
                                            tostring(f2 and f2.name),
                                            tostring(m1),
                                            tostring(m2 and m2.name)
                                        )
                                    )
                                end
                                if f1 then
                                    blocked[fn] = (blocked[fn] or 0) + 1
                                else
                                    clear[fn] = (clear[fn] or 0) + 1
                                end
                            end
                        end
                    end
                end
                hits = hits + m.hits
                assert.equals(m, Terrain._q_memo)
                Terrain.query_memo_end()
                assert.is_nil(Terrain._q_memo)
            end
            -- not vacuous: both answers seen for every function, and the second round was served by the memo
            for _, fn in ipairs(FNS) do
                assert.is_true((blocked[fn] or 0) > 50, fn .. " blocked " .. tostring(blocked[fn]))
                assert.is_true((clear[fn] or 0) > 50, fn .. " clear " .. tostring(clear[fn]))
            end
            assert.is_true(cases > 20000, "cases " .. cases)
            assert.is_true(hits >= cases / 2, "hits " .. hits .. " of " .. cases)
        end
    )

    describe("TM2. every term of the key", function()
        -- the variants of one question that change exactly one term
        local function variants(seg, kinds, radius, rnd)
            local a, b = seg[1], seg[2]
            local function at(p, i, v)
                local q = { p[1], p[2], p[3] }
                q[i] = v
                return q
            end
            local other = KINDS[1 + math.floor(rnd() * #KINDS)]
            return {
                ax = { { at(a, 1, a[1] + (rnd() - 0.5) * 4), b }, kinds, radius },
                az = { { at(a, 3, a[3] + (rnd() - 0.5) * 4), b }, kinds, radius },
                bx = { { a, at(b, 1, b[1] + (rnd() - 0.5) * 4) }, kinds, radius },
                bz = { { a, at(b, 3, b[3] + (rnd() - 0.5) * 4) }, kinds, radius },
                swap = { { b, a }, kinds, radius },
                kinds = { seg, other, radius },
                radius = { seg, kinds, radius + 0.25 + rnd() * 1.5 },
            }
        end
        -- which terms each function reads (circle: the first point, the radius, the kinds)
        local TERMS = {
            segment_blocked_by_region = { "ax", "az", "bx", "bz", "swap", "kinds" },
            band_blocked_by_region = { "ax", "az", "bx", "bz", "swap", "kinds", "radius" },
            circle_overlaps_region = { "ax", "az", "kinds", "radius" },
        }
        for _, fn in ipairs(FNS) do
            for _, term in ipairs(TERMS[fn]) do
                it(fn .. " / " .. term, function()
                    State.terrain_pieces = pieces_of("E")
                    local rnd = lcg(#fn * 31 + #term)
                    local segs = segments(State.terrain_pieces, rnd, 200)
                    local found = 0
                    for si, seg in ipairs(segs) do
                        local kinds = KINDS[1 + (si % #KINDS)]
                        local radius = RADII[1 + (si % #RADII)]
                        -- (array positions only: the variants write one coordinate by index)
                        local v = seg[1][1] and seg[2][1] and variants(seg, kinds, radius, rnd)[term]
                        local f1 = v and fresh(fn, seg, kinds, radius)
                        local f2 = v and fresh(fn, v[1], v[2], v[3])
                        if v and f1 ~= f2 then
                            found = found + 1
                            -- a fresh memo per pair: the first question is kept, then the second is asked
                            Terrain.query_memo_begin()
                            local m1 = ask(fn, seg, kinds, radius)
                            local m2 = ask(fn, v[1], v[2], v[3])
                            Terrain.query_memo_end()
                            assert.equals(f1, m1)
                            assert.equals(f2, m2, fn .. " " .. term .. " pair " .. si)
                            -- and the other way round
                            Terrain.query_memo_begin()
                            m2 = ask(fn, v[1], v[2], v[3])
                            m1 = ask(fn, seg, kinds, radius)
                            Terrain.query_memo_end()
                            assert.equals(f1, m1)
                            assert.equals(f2, m2)
                        end
                    end
                    assert.is_true(found >= 3, "pairs whose answers differ in " .. term .. ": " .. found)
                end)
            end
        end
    end)

    it("TM2b. a kind set to false is not in the set (kinds are read as truth values)", function()
        State.terrain_pieces = pieces_of("E")
        local segs = segments(State.terrain_pieces, lcg(41), 200)
        local with_false = { tall = true, short = false }
        local found = 0
        for _, seg in ipairs(segs) do
            for _, fn in ipairs(FNS) do
                local f1 = fresh(fn, seg, KINDS[3], 0.5)
                local f2 = fresh(fn, seg, with_false, 0.5)
                if f1 ~= f2 then
                    found = found + 1
                    Terrain.query_memo_begin()
                    assert.equals(f1, (ask(fn, seg, KINDS[3], 0.5)))
                    assert.equals(f2, (ask(fn, seg, with_false, 0.5)))
                    Terrain.query_memo_end()
                end
            end
        end
        assert.is_true(found >= 3, "pairs " .. found)
    end)

    it("TM2c. the kinds key cannot collide: one kind named like a joined pair, an empty name, no kinds", function()
        State.terrain_pieces = pieces_of("E")
        local segs = segments(State.terrain_pieces, lcg(43), 200)
        -- each odd set matches no region (all are tall or short): clear where the pair reads blocked
        local odd = { { ["4:tall;5:short"] = true }, { [""] = true }, {} }
        local found = 0
        for _, seg in ipairs(segs) do
            for _, fn in ipairs(FNS) do
                local f1 = fresh(fn, seg, KINDS[3], 0.5)
                if f1 then
                    found = found + 1
                    for _, kinds in ipairs(odd) do
                        Terrain.query_memo_begin()
                        assert.is_true((ask(fn, seg, KINDS[3], 0.5)))
                        assert.is_false((ask(fn, seg, kinds, 0.5)))
                        Terrain.query_memo_end()
                        Terrain.query_memo_begin()
                        assert.is_false((ask(fn, seg, kinds, 0.5)))
                        assert.is_true((ask(fn, seg, KINDS[3], 0.5)))
                        Terrain.query_memo_end()
                    end
                end
            end
            if found >= 5 then
                break
            end
        end
        assert.is_true(found >= 5, "blocked questions " .. found)
    end)

    describe("TM3. the terrain state is part of the key", function()
        -- a question blocked on game E's terrain: the segment straight through a tall region's middle
        local function through_tall(pieces)
            for _, e in ipairs(pieces) do
                for _, r in ipairs(e.regions) do
                    if r.kind == "tall" then
                        local cx, cz, n = 0, 0, #r.polygon
                        for _, v in ipairs(r.polygon) do
                            cx, cz = cx + v[1] / n, cz + v[2] / n
                        end
                        return { cx - 30, 1, cz }, { cx + 30, 1, cz }, e, r
                    end
                end
            end
        end

        it("TM3a. a REPLACED terrain list is another state (the same length, every region moved away)", function()
            State.terrain_pieces = pieces_of("E")
            local a, b = through_tall(State.terrain_pieces)
            Terrain.query_memo_begin()
            assert.is_true((Terrain.segment_blocked_by_region(a, b, KINDS[1])))
            local moved = pieces_of("E")
            for _, e in ipairs(moved) do
                for _, r in ipairs(e.regions) do
                    for _, v in ipairs(r.polygon) do
                        v[2] = v[2] + 500
                    end
                end
            end
            State.terrain_pieces = moved
            assert.is_false((Terrain.segment_blocked_by_region(a, b, KINDS[1])))
            State.terrain_pieces = {}
            assert.is_false((Terrain.segment_blocked_by_region(a, b, KINDS[1])))
            Terrain.query_memo_end()
        end)

        it("TM3b. a piece removed from the same list is another state", function()
            State.terrain_pieces = pieces_of("E")
            local a, b, e = through_tall(State.terrain_pieces)
            -- keep only that piece, then remove it in place
            for i = #State.terrain_pieces, 1, -1 do
                if State.terrain_pieces[i] ~= e then
                    table.remove(State.terrain_pieces, i)
                end
            end
            Terrain.query_memo_begin()
            assert.is_true((Terrain.band_blocked_by_region(a, b, 0.5, KINDS[3])))
            table.remove(State.terrain_pieces, 1)
            assert.is_false((Terrain.band_blocked_by_region(a, b, 0.5, KINDS[3])))
            Terrain.query_memo_end()
        end)

        it("TM3c. a resolved decision is another state (a region moved in place, the list untouched)", function()
            State.terrain_pieces = pieces_of("E")
            local a, b, _, r = through_tall(State.terrain_pieces)
            Terrain.query_memo_begin()
            assert.is_true((Terrain.circle_overlaps_region({ (a[1] + b[1]) / 2, 1, a[3] }, 0.5, KINDS[1])))
            for _, v in ipairs(r.polygon) do
                v[2] = v[2] + 500
            end
            r.footprint = nil
            State._decision_resolve_count = (State._decision_resolve_count or 0) + 1
            local fresh_answer = fresh("circle_overlaps_region", { { (a[1] + b[1]) / 2, 1, a[3] } }, KINDS[1], 0.5)
            assert.equals(fresh_answer, (Terrain.circle_overlaps_region({ (a[1] + b[1]) / 2, 1, a[3] }, 0.5, KINDS[1])))
            Terrain.query_memo_end()
        end)

        it("TM3d. the inch scale is part of the state (the radius readers convert with it)", function()
            State.terrain_pieces = pieces_of("E")
            local segs = segments(State.terrain_pieces, lcg(5), 200)
            local found = 0
            for _, seg in ipairs(segs) do
                Config.SCALE_FACTOR = saved_scale
                local f1 = fresh("band_blocked_by_region", seg, KINDS[3], 1.0)
                Config.SCALE_FACTOR = saved_scale * 3
                local f3 = fresh("band_blocked_by_region", seg, KINDS[3], 1.0)
                if f1 ~= f3 then
                    found = found + 1
                    Config.SCALE_FACTOR = saved_scale
                    Terrain.query_memo_begin()
                    assert.equals(f1, (ask("band_blocked_by_region", seg, KINDS[3], 1.0)))
                    Config.SCALE_FACTOR = saved_scale * 3
                    assert.equals(f3, (ask("band_blocked_by_region", seg, KINDS[3], 1.0)))
                    Terrain.query_memo_end()
                end
            end
            Config.SCALE_FACTOR = saved_scale
            assert.is_true(found >= 3, "pairs " .. found)
        end)
    end)

    it("TM4. a position that is not a pair of finite numbers is never kept", function()
        State.terrain_pieces = pieces_of("E")
        Terrain.query_memo_begin()
        local m = Terrain._q_memo
        local nan = 0 / 0
        -- (a float, computed at run time: a constant -0 is folded to 0 by the constant table)
        local zero = #{} + 0.0
        local negz = -zero
        assert.is_true(1 / negz < 0)
        local bad = {
            { nan, 1, 0 },
            { 0, 1, nan },
            { 1 / 0, 1, 0 },
            { "3", 1, "4" },
            {},
            -- -0: a table key cannot tell it from 0, so it is asked fresh
            { negz, 1, 2 },
            { 2, 1, negz },
        }
        for _, p in ipairs(bad) do
            for _, fn in ipairs(FNS) do
                local okf, f1, f2 = pcall(fresh, fn, { p, { 3, 1, 4 } }, KINDS[3], 0.5)
                local okm, m1, m2 = pcall(ask, fn, { p, { 3, 1, 4 } }, KINDS[3], 0.5)
                assert.equals(okf, okm)
                if okf then
                    assert.equals(f1, m1)
                    assert.is_true(rawequal(f2, m2))
                end
                -- (the circle reads one point: its second-point case is a good question, kept)
                if fn ~= "circle_overlaps_region" then
                    okf, f1 = pcall(fresh, fn, { { 3, 1, 4 }, p }, KINDS[3], 0.5)
                    okm, m1 = pcall(ask, fn, { { 3, 1, 4 }, p }, KINDS[3], 0.5)
                    assert.equals(okf, okm)
                    assert.equals(f1, m1)
                end
            end
        end
        assert.equals(0, m.size)
        -- and a radius that is not a finite number is not kept either
        Terrain.band_blocked_by_region({ 0, 1, 0 }, { 3, 1, 4 }, nan, KINDS[3])
        Terrain.circle_overlaps_region({ 0, 1, 0 }, "1", KINDS[3])
        -- nor a radius of -0
        Terrain.band_blocked_by_region({ 0, 1, 0 }, { 3, 1, 4 }, negz, KINDS[3])
        Terrain.circle_overlaps_region({ 0, 1, 0 }, negz, KINDS[3])
        Terrain.base_path_enters_terrain({ 0, 1, 0 }, { 3, 1, 4 }, negz, {
            name = "sq",
            footprint = Geometry.make_footprint({ { { 1, 1 }, { 2, 1 }, { 2, 2 }, { 1, 2 } } }, { 1, 1 }, 0),
        })
        assert.equals(0, m.size)
        Terrain.query_memo_end()
    end)

    describe("TM7. base_path_enters_terrain (Hazardous entering), the same memo", function()
        local BOXES = dofile("scripts/bot_match/terrain_fixture.lua")
        ---every seeker-box piece as an entry with its probed footprint (several polygons for some), on the board
        local function entries()
            local out = {}
            local k = 0
            for _, box in ipairs({
                "auric",
                "griza",
                "ingor",
                "liena",
                "londriel",
                "morrida",
                "polinore",
                "sigrith",
                "thundersteps",
                "vorendal",
            }) do
                for _, piece in ipairs(BOXES[box] or {}) do
                    k = k + 1
                    local polys = {}
                    for pi, poly in ipairs(piece.polygons) do
                        local q = {}
                        for v, xz in ipairs(poly) do
                            q[v] = { xz[1] + 2 * (k % 7), xz[2] - 3 * (k % 5) }
                        end
                        polys[pi] = q
                    end
                    out[#out + 1] = {
                        name = piece.key .. "#" .. k,
                        footprint = Geometry.make_footprint(polys, { 2 * (k % 7), -3 * (k % 5) }, 0),
                    }
                end
            end
            return out
        end
        local function fresh_p(a, b, r, e)
            local m = Terrain._q_memo
            Terrain._q_memo = nil
            local ok, v = pcall(Terrain.base_path_enters_terrain, a, b, r, e)
            Terrain._q_memo = m
            if not ok then
                error(v, 0)
            end
            return v
        end
        local function as_regions(e)
            local regions = {}
            for i, poly in ipairs(e.footprint.polygons) do
                regions[i] = { kind = "short", polygon = poly }
            end
            return { name = e.name, regions = regions }
        end
        local function board(es)
            State.terrain_pieces = {}
            for i, e in ipairs(es) do
                State.terrain_pieces[i] = as_regions(e)
            end
        end

        it(
            "TM7a. differential: every piece, random and degenerate segments, every radius, fresh = memo twice",
            function()
                local es = entries()
                assert.is_true(#es >= 20, "pieces " .. #es)
                board(es)
                local segs = segments(State.terrain_pieces, lcg(73), 120)
                Terrain.query_memo_begin()
                local m = Terrain._q_memo
                local cases, yes = 0, 0
                for _ = 1, 2 do
                    for si, seg in ipairs(segs) do
                        local r = RADII[1 + (si % #RADII)]
                        for ei = 1 + (si % 3), #es, 3 do
                            local e = es[ei]
                            local want = fresh_p(seg[1], seg[2], r, e)
                            assert.equals(want, Terrain.base_path_enters_terrain(seg[1], seg[2], r, e))
                            cases = cases + 1
                            if want then
                                yes = yes + 1
                            end
                        end
                    end
                end
                Terrain.query_memo_end()
                assert.is_true(cases > 10000 and yes > 300, "cases " .. cases .. " yes " .. yes)
                assert.is_true(m.hits >= cases / 2, "hits " .. m.hits)
            end
        )

        it("TM7b. every term: a coordinate, the radius, the entry, the entry's footprint replaced", function()
            local es = entries()
            board(es)
            local rnd = lcg(5)
            local segs = segments(State.terrain_pieces, rnd, 150)
            local found = {}
            for si, seg in ipairs(segs) do
                local a, b = seg[1], seg[2]
                if a[1] and b[1] then
                    local e = es[1 + (si % #es)]
                    local r = RADII[1 + (si % #RADII)]
                    local e2 = es[1 + ((si + 5) % #es)]
                    local square = Geometry.make_footprint({
                        {
                            { b[1] - 1, b[3] - 1 },
                            { b[1] + 1, b[3] - 1 },
                            { b[1] + 1, b[3] + 1 },
                            { b[1] - 1, b[3] + 1 },
                        },
                    }, { b[1], b[3] }, 0)
                    local vs = {
                        { "ax", { a[1] + (rnd() - 0.5) * 4, a[2], a[3] }, b, r, e },
                        { "bz", a, { b[1], b[2], b[3] + (rnd() - 0.5) * 4 }, r, e },
                        { "az", { a[1], a[2], a[3] + (rnd() - 0.5) * 4 }, b, r, e },
                        { "bx", a, { b[1] + (rnd() - 0.5) * 4, b[2], b[3] }, r, e },
                        { "radius", a, b, r + 0.5 + rnd(), e },
                        { "entry", a, b, r, e2 },
                    }
                    for _, v in ipairs(vs) do
                        local term = v[1]
                        local f1 = fresh_p(a, b, r, e)
                        local f2 = fresh_p(v[2], v[3], v[4], v[5])
                        if f1 ~= f2 then
                            found[term] = (found[term] or 0) + 1
                            Terrain.query_memo_begin()
                            assert.equals(f1, Terrain.base_path_enters_terrain(a, b, r, e))
                            assert.equals(f2, Terrain.base_path_enters_terrain(v[2], v[3], v[4], v[5]), term)
                            Terrain.query_memo_end()
                        end
                    end
                    -- the same entry, its footprint replaced in place (a re-posed piece): asked afresh
                    local f1 = fresh_p(a, b, r, e)
                    local saved = e.footprint
                    e.footprint = square
                    local f2 = fresh_p(a, b, r, e)
                    e.footprint = saved
                    if f1 ~= f2 then
                        found.footprint = (found.footprint or 0) + 1
                        Terrain.query_memo_begin()
                        assert.equals(f1, Terrain.base_path_enters_terrain(a, b, r, e))
                        e.footprint = square
                        assert.equals(f2, Terrain.base_path_enters_terrain(a, b, r, e))
                        e.footprint = saved
                        Terrain.query_memo_end()
                    end
                end
            end
            -- ("entry" with the same footprint table would read alike: the body reads the entry only through that
            -- table and the blob split made from it; the entry is in the key all the same)
            for _, term in ipairs({ "ax", "az", "bx", "bz", "radius", "entry", "footprint" }) do
                assert.is_true((found[term] or 0) >= 3, term .. " pairs " .. tostring(found[term]))
            end
        end)

        it("TM7c. an entry with no footprint yet (built from its radius on first read) is not kept", function()
            Terrain.query_memo_begin()
            local m = Terrain._q_memo
            local e = { name = "disc", radius = 1, position = { 0, 1, 0 } }
            local want = fresh_p({ -5, 1, 0 }, { 5, 1, 0 }, 0.5, { name = "disc", radius = 1, position = { 0, 1, 0 } })
            assert.equals(want, Terrain.base_path_enters_terrain({ -5, 1, 0 }, { 5, 1, 0 }, 0.5, e))
            assert.equals(0, m.size)
            Terrain.query_memo_end()
        end)
    end)

    describe("TM5. the memo lives inside one build", function()
        local AV, real_vm, seen
        before_each(function()
            State.round = 3
            State.current_phase = "action"
            State._legacy_effects = {}
            local card = CARD_DB["Cabra Mauler"]
            local stats = Bridge._map_card_stats(card)
            State.add_test_unit({
                unit_id = "M",
                owner = "player1",
                card_name = "Cabra Mauler",
                position = { 0, 1, 0 },
                stats = stats,
                skills = {},
                max_health = stats.hp,
                health = stats.hp,
            })
            local rcard = CARD_DB["Boneclaw Raider"]
            local rstats = Bridge._map_card_stats(rcard)
            State.add_test_unit({
                unit_id = "R",
                owner = "player2",
                card_name = "Boneclaw Raider",
                position = { 6, 1, 0 },
                stats = rstats,
                skills = {},
                max_health = rstats.hp,
                health = rstats.hp,
            })
            State.current_activation = { unit_id = "M", ap_remaining = 2, ap = 2 }
            State.terrain_pieces = pieces_of("E")
            Engagement.update()
            dofile("lua/agent_view.lua")
            AV = AgentView
            AV.C.me = "player1"
            seen = {}
            real_vm = Movement.validate_move
            Movement.validate_move = function(...)
                seen[#seen + 1] = Terrain._q_memo
                return real_vm(...)
            end
        end)
        after_each(function()
            Movement.validate_move = real_vm
            State.current_activation = nil
            rawset(_G, "AgentView", nil)
        end)

        it("TM5a. on during the view, the query and the rows; gone after each", function()
            AV.view("M")
            assert.is_true(#seen > 0)
            for _, m in ipairs(seen) do
                assert.is_table(m)
            end
            assert.is_nil(Terrain._q_memo)
            seen = {}
            AV.C.me = "player1"
            AV.query({ op = "view" })
            assert.is_true(#seen > 0)
            assert.is_table(seen[1])
            assert.is_nil(Terrain._q_memo)
        end)

        it("TM5b. a memo left by a build cut short is replaced at the next entry", function()
            local left = { stale = true, v = {}, size = 0, hits = 0, misses = 0 }
            Terrain._q_memo = left
            AV.view("M")
            assert.is_true(#seen > 0)
            for _, m in ipairs(seen) do
                assert.is_false(rawequal(m, left))
            end
            assert.is_nil(Terrain._q_memo)
        end)

        it("TM5c. switch off: no memo is made", function()
            Terrain.QUERY_MEMO = false
            -- (the move-check spy may be served by a cross-build cache here; the entry's own call is the witness)
            local begun, real_begin = {}, Terrain.query_memo_begin
            Terrain.query_memo_begin = function()
                local m = real_begin()
                begun[#begun + 1] = { m, Terrain._q_memo }
                return m
            end
            AV.view("M")
            Terrain.query_memo_begin = real_begin
            assert.equals(1, #begun)
            assert.is_nil(begun[1][1])
            assert.is_nil(begun[1][2])
            for i = 1, #seen do
                assert.is_nil(seen[i])
            end
        end)

        it("TM6. the view reads the same with the memo and with the switch off", function()
            -- a unit near the terrain, so its move plans meet regions
            local e = State.terrain_pieces[1]
            local v = e.regions[1].polygon[1]
            State.units.M.position = { v[1] + 2, 1, v[2] + 2 }
            Engagement.update()
            local with = AV.view("M", true)
            Terrain.QUERY_MEMO = false
            AV._exp_cache, AV._closed_cache = nil, nil
            local without = AV.view("M", true)
            assert.is_table(with)
            assert.same(with, without)
        end)
    end)
end)
