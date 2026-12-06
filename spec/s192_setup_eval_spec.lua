-- S192 Stage A: SetupEval -- judging deployment corners by real path reach
-- during setup (terrain and husks down, no units yet).
--
-- Boards use REAL terrain: the shipped pieces' captured footprints
-- (scripts/bot_match/terrain_fixture.lua, read only) and their CARD_DB
-- texture-variant regions, registered through Terrain.register_terrain as
-- placement does. Husks are guid-less (Placement.HUSK_BASE_RADIUS, 0.4").
--
--   1. empty board: opposite fields are mirror images; a centre husk races 0.
--   2. a wall that forces a detour: a husk equidistant in a straight line is
--      not equidistant by path, and the race favours the open side.
--   3. a corner boxed in for a large base but not a small one.
--   4. hold: tall terrain within 3" of a husk on corner c's side.
--   5. the field cache: same board -> same field; a moved piece -> new field.
--   6. corner_value orders the corners sensibly on boards 2 and 4.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("phases")
require("bidding")
require("movement")
require("geometry")
require("engagement")
require("combat")
require("terrain")
require("placement")
require("bridge")
require("setup_eval")

local FIX = dofile("scripts/bot_match/terrain_fixture.lua")
local PRISTINE_EVENTS = Events.snapshot()

local function footprint(rec, x, z, yaw)
    local polys = {}
    for _, poly in ipairs(rec.polygons) do
        local pp = {}
        for _, v in ipairs(poly) do
            pp[#pp + 1] = { v[1], v[2] }
        end
        polys[#polys + 1] = pp
    end
    local base = Geometry.make_footprint(polys, { 0, 0 }, rec.probe_rotation_y or 0)
    return Geometry.transform_footprint(base, { x, z }, yaw)
end

local n_pieces = 0
---Register shipped piece `idx` of `seeker`'s box at (x, z), yaw degrees.
local function piece(seeker, idx, x, z, yaw)
    local rec = assert(FIX[seeker][idx], "no fixture piece")
    n_pieces = n_pieces + 1
    Terrain.register_terrain({
        guid = "terr_" .. n_pieces,
        card_name = rec.card_name,
        texture_url = rec.image,
        position = { x, 1, z },
        rotation_y = yaw or 0,
        footprint = footprint(rec, x, z, yaw or 0),
        skills = {},
    })
    local e = State.terrain_pieces[#State.terrain_pieces]
    assert(#e.regions > 0, "fixture piece resolved no regions")
    return e
end

local function husk(id, x, z)
    State.husks[id] = { position = { x, 1.05, z }, active = true }
end

local function race_of(rows, id)
    for _, r in ipairs(rows) do
        if r.id == id then
            return r
        end
    end
    error("no husk row " .. id)
end

-- Board 2: a wall of three solid Starcast Halls blocks across the 1 <-> 4
-- diagonal on corner 1's side (x + z = 12), the husk at the centre. Corner 1
-- walks round its ends (measured: 20.8" against 14.0" from corner 4).
local function board_wall()
    piece("londriel", 4, 6, 6, 45)
    piece("morrida", 4, 3.2, 8.8, 45)
    piece("polinore", 4, 8.8, 3.2, 45)
    husk("h1", 0, 0)
end

-- Board 3: corner 1 (15, 15) walled in by an L of solid blocks, leaving a
-- ~1.8" gap at each board edge (a small base, 1.2" wide, fits; a large one,
-- 2.4" wide, does not).
local function board_boxed()
    piece("londriel", 4, 7, 11.0, 90)
    piece("morrida", 4, 7, 6.8, 90)
    piece("polinore", 4, 11.0, 7, 0)
    husk("h1", 0, 0)
end

-- Board 4: a centre husk with a solid tall block just off it toward corner 1
-- (off the diagonal, so it barely touches the race).
local function board_hold()
    piece("londriel", 5, 3.5, 0.5, 0)
    husk("h1", 0, 0)
end

before_each(function()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    Terrain.reset()
    State.terrain_pieces = {}
    State.husks = {}
    State.units = {}
    n_pieces = 0
    SetupEval.clear_cache()
end)

after_each(function()
    SetupEval.clear_cache()
    _tts_mock.restore()
end)

describe("S192 SetupEval basics", function()
    it("pairs each corner with its opposite", function()
        assert.are.equal(4, SetupEval.opposite(1))
        assert.are.equal(3, SetupEval.opposite(2))
        assert.are.equal(2, SetupEval.opposite(3))
        assert.are.equal(1, SetupEval.opposite(4))
    end)

    it("1. empty board: opposite fields mirror and a centre husk races 0", function()
        husk("h1", 0, 0)
        local f1 = SetupEval.reach_field(1, SetupEval.LARGE_BASE)
        local f4 = SetupEval.reach_field(4, SetupEval.LARGE_BASE)
        assert.are.equal(1, f1.corner)
        assert.are.equal(SetupEval.LARGE_BASE, f1.radius)
        -- inside the zone: 0
        assert.are.equal(0, f1.at(12, 12))
        -- point reflection through the centre maps field 1 onto field 4
        for _, p in ipairs({ { 5, 3 }, { -4, 7 }, { 0, -9 }, { 10, -10 }, { -12, -6 } }) do
            local a, b = f1.at(p[1], p[2]), f4.at(-p[1], -p[2])
            assert.is_number(a)
            assert.is_true(math.abs(a - b) < 1e-9)
        end
        -- path inches are at least the straight line from the farthest
        -- centre a base wholly inside the zone can have (fix round R6)
        local d = f1.at(0, 5)
        local straight = math.sqrt(15 * 15 + 10 * 10) - (Config.DEPLOYMENT_ZONE_RADIUS - SetupEval.LARGE_BASE)
        assert.is_true(d >= straight - 1.0)
        assert.is_true(d <= straight * 1.1 + 1.0)
        local rows = SetupEval.husk_race()
        assert.are.equal(1, #rows)
        local r = rows[1]
        assert.are.equal("h1", r.id)
        assert.is_true(math.abs(r.race[1]) < 1e-9)
        assert.is_true(math.abs(r.race[4]) < 1e-9)
        assert.is_true(math.abs(r.dist[1] - r.dist[2]) < 1e-9)
        assert.is_true(math.abs(r.margin) < 1e-9)
    end)
end)

describe("S192 fix round R6 -- the zone seeds", function()
    it("seed only cells where the base lies wholly inside the zone", function()
        local c1 = Config.DEPLOYMENT_CORNERS[1]
        local R = Config.DEPLOYMENT_ZONE_RADIUS
        for _, rad in ipairs({ SetupEval.LARGE_BASE, SetupEval.SMALL_BASE }) do
            local f = SetupEval.reach_field(1, rad)
            for i = 1, f.nx * f.nz do
                local i0 = i - 1
                local x, z = f.x0 + (i0 % f.nx) * f.grid, f.z0 + math.floor(i0 / f.nx) * f.grid
                local d = math.sqrt((x - c1[1]) ^ 2 + (z - c1[3]) ^ 2)
                local v = f.dist[i]
                if v ~= nil and d <= R - rad then
                    assert.are.equal(0, v, "a deployable centre is a seed: " .. x .. "," .. z)
                elseif v ~= nil and d > R - rad + 1e-6 then
                    assert.is_true(v > 0, "a centre whose base leaves the zone is not a seed: " .. x .. "," .. z)
                end
            end
        end
        -- (11, 12): inside the zone's 6" but a 1.2" base there crosses its rim
        local f = SetupEval.reach_field(1, SetupEval.LARGE_BASE)
        assert.is_true(f.at(11, 12) > 0)
        assert.are.equal(0, f.at(12, 12))
    end)
end)

describe("S192 fix round -- the resumable builder", function()
    local function same_field(a, b)
        assert.are.equal(a.reached, b.reached)
        for i = 1, a.nx * a.nz do
            assert.are.equal(a.dist[i], b.dist[i])
        end
    end

    it("a job stepped in small slices builds exactly the synchronous fields", function()
        board_wall()
        local want = { { 1, SetupEval.LARGE_BASE }, { 4, SetupEval.LARGE_BASE }, { 1, SetupEval.SMALL_BASE } }
        local sync = {}
        for i, w in ipairs(want) do
            sync[i] = SetupEval.reach_field(w[1], w[2])
        end
        SetupEval.clear_cache()
        local job = SetupEval.job(want)
        local steps = 0
        while true do
            local done, spent = SetupEval.job_step(job, 40)
            steps = steps + 1
            assert.is_true(spent > 0, "every step progresses")
            assert.is_true(spent <= 40, "a step stays in its budget")
            if done then
                break
            end
            assert.is_true(steps < 10000)
        end
        assert.is_true(steps > 20, "it really was sliced")
        for i, w in ipairs(want) do
            same_field(sync[i], SetupEval.reach_field(w[1], w[2]))
        end
        assert.is_true(SetupEval.ready(want))
    end)

    it("a patched hypothetical grid equals the grid computed from scratch", function()
        board_wall()
        local base = SetupEval.job({ { 1, SetupEval.LARGE_BASE } })
        SetupEval.job_step(base, math.huge)
        local rec = FIX.griza[2]
        local spots = { { -6, -2, 0 }, { 0, 0, 90 }, { 10, -10, 0 }, { -13, 12, 90 }, { 3, -6, 45 }, { -4, 4, 30 } }
        for _, at in ipairs(spots) do
            local function enter(fn)
                local orig = State.terrain_pieces
                local tmp = {}
                for i, e in ipairs(orig) do
                    tmp[i] = e
                end
                State.terrain_pieces = tmp
                local ok, a = pcall(function()
                    Terrain.register_terrain({
                        guid = SetupEval.HYP_GUID,
                        card_name = rec.card_name,
                        texture_url = rec.image,
                        position = { at[1], 1, at[2] },
                        rotation_y = at[3],
                        footprint = footprint(rec, at[1], at[2], at[3]),
                        skills = {},
                    })
                    return fn()
                end)
                State.terrain_pieces = orig
                assert(ok, a)
                return a
            end
            local want = { { 1, SetupEval.LARGE_BASE }, { 4, SetupEval.LARGE_BASE } }
            local patched = SetupEval.job(want, { enter = enter, base_legal = base.entry.legal })
            local c0 = SetupEval.stats.cells
            SetupEval.job_step(patched, math.huge)
            local patched_cells = SetupEval.stats.cells - c0
            SetupEval.clear_cache()
            local full = SetupEval.job(want, { enter = enter })
            c0 = SetupEval.stats.cells
            SetupEval.job_step(full, math.huge)
            local full_cells = SetupEval.stats.cells - c0
            assert.is_true(patched_cells < full_cells / 3, "the patch recomputes few cells")
            local k = string.format("%.3f", SetupEval.LARGE_BASE)
            local a, b = patched.entry.legal[k].legal, full.entry.legal[k].legal
            local n_changed = 0
            for i = 1, #b do
                assert.are.equal(b[i], a[i], "cell " .. i)
                if b[i] ~= base.entry.legal[k].legal[i] then
                    n_changed = n_changed + 1
                end
            end
            assert.is_true(n_changed > 0, "fixture: the piece blocks cells")
            -- the extra edges (R8) too: every cell's list equal
            local ea, eb = patched.entry.legal[k].edges, full.entry.legal[k].edges
            for i = 1, #b do
                assert.are.same(eb[i], ea[i], "edges of cell " .. i)
            end
            for _, w in ipairs(want) do
                local key = w[1] .. "|" .. k
                assert.are.same(full.entry.fields[key].dist, patched.entry.fields[key].dist)
            end
            SetupEval.clear_cache()
            base = SetupEval.job({ { 1, SetupEval.LARGE_BASE } })
            SetupEval.job_step(base, math.huge)
        end
    end)
end)

-- R8 (harness run 20261205T083157Z, game 3): two Starcast Halls of that
-- board (its pieces tr1 and tr4, captured footprints and regions) leave
-- corner 1 two exits a hair wider than a large base -- legal centres in a
-- sliver no 1" lattice cell lands in, and a step past a cut corner. The
-- plain 8-connected lattice read corner 1 sealed off from three husks.
local R8 = {
    {
        guid = "tr1",
        x = 10,
        z = 6,
        polygons = {
            { { 5.36, 5.49 }, { 5.61, 4.99 }, { 5.86, 4.99 }, { 5.86, 6.99 }, { 5.61, 6.99 }, { 5.36, 6.49 } },
            { { 6.11, 3.99 }, { 6.86, 3.24 }, { 7.11, 3.24 }, { 7.11, 8.24 }, { 6.61, 8.24 }, { 6.11, 7.49 } },
            {
                { 7.36, 2.99 },
                { 7.86, 2.49 },
                { 8.86, 2.24 },
                { 10.36, 2.24 },
                { 11.11, 2.49 },
                { 12.11, 2.99 },
                { 13.61, 3.99 },
                { 14.11, 4.74 },
                { 14.36, 5.74 },
                { 14.36, 7.49 },
                { 14.11, 7.99 },
                { 13.61, 8.49 },
                { 12.86, 8.99 },
                { 12.36, 9.24 },
                { 10.61, 9.74 },
                { 8.36, 9.74 },
                { 7.61, 9.24 },
                { 7.36, 8.99 },
            },
        },
        regions = {
            {
                { 10.35, 5.11 },
                { 10.83, 5.62 },
                { 10.78, 6.19 },
                { 10.39, 6.47 },
                { 9.72, 6.41 },
                { 9.52, 6.01 },
                { 9.58, 5.52 },
                { 9.83, 5.17 },
                { 10.08, 5.11 },
                { 10.35, 5.09 },
            },
            {
                { 10.82, 2.65 },
                { 10.53, 2.71 },
                { 10.42, 3.22 },
                { 9.71, 3.09 },
                { 8.68, 2.82 },
                { 8.67, 2.45 },
                { 9.19, 2.27 },
                { 9.94, 2.29 },
                { 10.28, 2.35 },
                { 10.83, 2.65 },
            },
            {
                { 14.37, 6.11 },
                { 14.46, 6.6 },
                { 14.39, 7.18 },
                { 13.98, 7.75 },
                { 13.44, 7.53 },
                { 13.63, 7.23 },
                { 13.8, 7.12 },
                { 13.78, 6.99 },
                { 13.47, 6.93 },
                { 13.61, 6.38 },
                { 14.09, 6.47 },
                { 14.21, 6.14 },
                { 14.38, 6.08 },
            },
            { { 7.75, 8.41 }, { 8.65, 9.16 }, { 8.46, 9.62 }, { 7.7, 9.21 }, { 7.36, 8.72 }, { 7.76, 8.42 } },
            {
                { 5.83, 4.96 },
                { 5.84, 5.29 },
                { 6.09, 5.36 },
                { 6.13, 5.6 },
                { 6.51, 5.78 },
                { 6.51, 5.96 },
                { 6.73, 6.03 },
                { 6.79, 6.72 },
                { 6.22, 6.86 },
                { 6.16, 7.16 },
                { 5.88, 7.07 },
                { 5.58, 6.4 },
                { 5.54, 5.64 },
                { 5.64, 5.22 },
                { 5.86, 4.94 },
            },
        },
    },
    {
        guid = "tr4",
        x = 2,
        z = 12,
        polygons = {
            {
                { 1.48, 14.27 },
                { 0.98, 14.02 },
                { 0.73, 13.77 },
                { 0.23, 12.52 },
                { 0.23, 11.52 },
                { 0.48, 10.77 },
                { 1.48, 9.77 },
                { 2.98, 9.77 },
                { 3.23, 10.02 },
                { 3.73, 11.02 },
                { 3.73, 13.02 },
                { 3.23, 13.77 },
                { 2.98, 14.02 },
                { 2.48, 14.27 },
            },
        },
        regions = {
            {
                { 0.26, 11.72 },
                { 0.69, 10.66 },
                { 1.34, 9.99 },
                { 1.91, 9.75 },
                { 2.57, 9.8 },
                { 3.01, 10.03 },
                { 3.51, 10.91 },
                { 3.71, 11.6 },
                { 3.71, 12.49 },
                { 3.57, 13.1 },
                { 3.09, 13.79 },
                { 2.31, 14.19 },
                { 1.68, 14.24 },
                { 1.04, 13.84 },
                { 0.71, 13.44 },
                { 0.44, 12.72 },
                { 0.27, 12.21 },
                { 0.27, 11.7 },
            },
        },
    },
}

local function board_r8()
    for _, t in ipairs(R8) do
        local regions = {}
        for i, poly in ipairs(t.regions) do
            regions[i] = { kind = "tall", polygon = poly }
        end
        Terrain.register_terrain({
            guid = t.guid,
            card_name = "Starcast Halls",
            position = { t.x, 1, t.z },
            footprint = Geometry.make_footprint(t.polygons, { t.x, t.z }, 0),
            regions = regions,
            skills = {},
        })
    end
    husk("husk_1", 9, -12)
    husk("husk_2", 5, 11)
    husk("husk_3", -9, 12)
    husk("husk_4", 7, 0)
end

describe("S192 fix round R8 -- a gap a hair wider than the base", function()
    after_each(function()
        SetupEval.EXTRA_EDGES = true
        SetupEval.SUBCELL = true
    end)

    it("the plain lattice reads corner 1 sealed; the extra edges find the way out", function()
        board_r8()
        -- (S194: the sub-cell nodes find these gaps too: off for both reads,
        -- so this is the extra edges' own cover)
        SetupEval.SUBCELL = false
        local rows = SetupEval.husk_race() -- the default: extra edges on
        SetupEval.EXTRA_EDGES = false
        local plain = SetupEval.husk_race()
        SetupEval.EXTRA_EDGES = true
        local sealed = 0
        for _, r in ipairs(plain) do
            if r.dist[1] == nil then
                sealed = sealed + 1
            end
        end
        assert.are.equal(3, sealed, "fixture: the 8-connected lattice misses both gaps")
        local c1 = Config.DEPLOYMENT_CORNERS[1]
        for _, r in ipairs(rows) do
            local d = r.dist[1]
            assert.is_number(d, "corner 1 reaches " .. r.id)
            -- never shorter than the straight line from a deployable centre
            local straight = math.sqrt((r.pos.x - c1[1]) ^ 2 + (r.pos.z - c1[3]) ^ 2)
                - (Config.DEPLOYMENT_ZONE_RADIUS - SetupEval.LARGE_BASE)
                - (SetupEval.LARGE_BASE + 0.4)
            assert.is_true(d >= straight - 1e-6, r.id .. " " .. d .. " >= " .. straight)
        end
        -- (husk_4 at (7, 0): the measured walk out of corner 1 is ~10.7")
        local h4 = race_of(rows, "husk_4")
        assert.is_true(h4.dist[1] < 14, "husk_4 by the near gap: " .. h4.dist[1])
    end)

    it("every extra edge is a move the engine's own segment predicate accepts", function()
        board_r8()
        local f = SetupEval.reach_field(1)
        assert.is_table(f)
        local job = SetupEval.job({ { 1, SetupEval.LARGE_BASE } })
        SetupEval.job_step(job, math.huge)
        local grid = job.entry.legal[string.format("%.3f", SetupEval.LARGE_BASE)]
        local seg_ok = Movement._find_path_predicates(SetupEval.LARGE_BASE, nil, {})
        local n = 0
        for i, e in pairs(grid.edges) do
            local i0 = i - 1
            local a = { -15 + (i0 % grid.nx), 0, -15 + math.floor(i0 / grid.nx) }
            for k = 1, #e, 2 do
                local j0 = e[k] - 1
                local b = { -15 + (j0 % grid.nx), 0, -15 + math.floor(j0 / grid.nx) }
                assert.is_true(seg_ok(a, b))
                assert.is_true(math.abs(e[k + 1] - math.sqrt((a[1] - b[1]) ^ 2 + (a[3] - b[3]) ^ 2)) < 1e-9)
                n = n + 1
            end
        end
        assert.is_true(n > 0, "fixture: extra edges exist")
    end)
end)

describe("S192 SetupEval path reach", function()
    it("2. a wall forces a detour: the race favours the open side", function()
        board_wall()
        local r = race_of(SetupEval.husk_race(), "h1")
        -- straight line: equidistant
        local c1, c4 = Config.DEPLOYMENT_CORNERS[1], Config.DEPLOYMENT_CORNERS[4]
        assert.are.equal(math.sqrt(c1[1] ^ 2 + c1[3] ^ 2), math.sqrt(c4[1] ^ 2 + c4[3] ^ 2))
        assert.is_number(r.dist[1])
        assert.is_number(r.dist[4])
        assert.is_true(r.dist[1] > r.dist[4] + 2, "wall side is not longer by path")
        assert.is_true(r.race[4] > 2)
        assert.are.equal(-r.race[4], r.race[1])
        assert.is_true(r.first ~= 1)
    end)

    it("3. a corner boxed for a large base but not a small one", function()
        board_boxed()
        local small = SetupEval.lines(1, { radius = SetupEval.SMALL_BASE })
        local large = SetupEval.lines(1, { radius = SetupEval.LARGE_BASE })
        local open_large = SetupEval.lines(4, { radius = SetupEval.LARGE_BASE })
        assert.is_true(large.exit_room < small.exit_room)
        assert.is_true(large.exit_room < open_large.exit_room / 2)
        local rs = race_of(SetupEval.husk_race({ radius = SetupEval.SMALL_BASE }), "h1")
        local rl = race_of(SetupEval.husk_race({ radius = SetupEval.LARGE_BASE }), "h1")
        assert.is_number(rs.dist[1])
        assert.is_true(rl.dist[1] == nil or rl.dist[1] > rs.dist[1] + 10)
        -- the large field never leaves the box
        local fl = SetupEval.reach_field(1, SetupEval.LARGE_BASE)
        assert.is_nil(fl.at(0, 0))
        assert.is_number(fl.at(12, 12))
    end)

    it("4. hold: tall terrain near the husk on corner 1's side only", function()
        board_hold()
        local r = race_of(SetupEval.husk_race(), "h1")
        assert.is_true(r.hold[1])
        assert.is_false(r.hold[4])
        -- the same board with the husk 8" away from the piece: no hold
        State.husks = {}
        husk("h2", -6, -6)
        local r2 = race_of(SetupEval.husk_race(), "h2")
        assert.is_false(r2.hold[1])
    end)
end)

describe("S192 SetupEval cache", function()
    it("5. the same board serves the cached field; a moved piece rebuilds it", function()
        local e = piece("londriel", 4, 6, 6, 45)
        husk("h1", 0, 0)
        local a = SetupEval.reach_field(1, SetupEval.LARGE_BASE)
        local b = SetupEval.reach_field(1, SetupEval.LARGE_BASE)
        assert.are.equal(a, b)
        -- another radius or corner is another field
        assert.are_not.equal(a, SetupEval.reach_field(1, SetupEval.SMALL_BASE))
        assert.are_not.equal(a, SetupEval.reach_field(4, SetupEval.LARGE_BASE))
        -- move the piece (re-registered the way placement re-confirms it)
        Terrain.reset()
        State.terrain_pieces = {}
        local moved = piece("londriel", 4, -6, -6, 45)
        assert.is_not_nil(moved)
        local c = SetupEval.reach_field(1, SetupEval.LARGE_BASE)
        assert.are_not.equal(a, c)
        assert.is_not_nil(e)
        -- moving a husk also invalidates
        local d = SetupEval.reach_field(1, SetupEval.LARGE_BASE)
        assert.are.equal(c, d)
        State.husks.h1.position = { 2, 1.05, 2 }
        assert.are_not.equal(d, SetupEval.reach_field(1, SetupEval.LARGE_BASE))
        -- clear_cache drops it
        local f = SetupEval.reach_field(1, SetupEval.LARGE_BASE)
        SetupEval.clear_cache()
        assert.are_not.equal(f, SetupEval.reach_field(1, SetupEval.LARGE_BASE))
    end)

    it("never mutates State", function()
        board_wall()
        local before = #State.terrain_pieces
        local hx = State.husks.h1.position[1]
        SetupEval.snapshot()
        assert.are.equal(before, #State.terrain_pieces)
        assert.are.equal(hx, State.husks.h1.position[1])
        assert.is_nil(State.units.x)
    end)
end)

describe("S192 SetupEval corner_value", function()
    it("6a. the wall board prefers the open corner 4 over the walled corner 1", function()
        board_wall()
        local v1, t1 = SetupEval.corner_value(1)
        local v4, t4 = SetupEval.corner_value(4)
        assert.is_true(v4 > v1)
        for _, k in ipairs({ "race", "hold", "exit", "lines" }) do
            assert.is_number(t1[k])
            assert.is_number(t4[k])
        end
        assert.is_true(t4.race > 0)
        local snap = SetupEval.snapshot()
        assert.are.equal(4, #snap.corners)
        assert.are.equal(v4, snap.corners[4].value)
        assert.are.equal(1, #snap.husks)
    end)

    it("6b. the hold board prefers corner 1 over corner 4", function()
        board_hold()
        local v1, t1 = SetupEval.corner_value(1)
        local v4 = SetupEval.corner_value(4)
        assert.is_true(t1.hold > 0)
        assert.is_true(v1 > v4)
    end)

    it("weights are a table later tuning can change", function()
        board_hold()
        local v1 = SetupEval.corner_value(1)
        local saved = SetupEval.W.hold
        SetupEval.W.hold = saved * 2
        local v1b = SetupEval.corner_value(1)
        SetupEval.W.hold = saved
        assert.is_true(v1b > v1)
    end)
end)
