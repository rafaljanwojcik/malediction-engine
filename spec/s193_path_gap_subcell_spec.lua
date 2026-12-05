-- S193 (online live game): Movement.find_move_path through a gap only slightly
-- wider than the mover's base, with a bend AFTER the gap.
--
-- Root cause: the lazy Theta* search places its nodes on a lattice of
-- PATH_GRID_INCHES anchored on the unit, and every node must be a legal
-- waypoint. A gap a hair wider than the base leaves a centre slot narrower
-- than the pitch; no lattice node lands in it, so nothing beyond the gap is
-- ever expanded. Only the "goal straight from an expanded node" shot (m2) got
-- through, so a straight move through the gap worked and any route bending
-- after it read "No route within 7"".
--
-- Fix: a FALLBACK pass. Only when the lattice search answers "no path", the
-- passes run once more (sharing the cap) with every lattice point that fails
-- the node test probing sub-cell offsets (step/4 spacing, |di|,|dj| <= step/2,
-- nearest first, fixed order); the first that passes is the node's position.
--
--   F1     a route the lattice finds is untouched: no fallback ran.
--   F2     the owner's goals are found BY the fallback (stats.subcell).
--   F3     "node cap" from the lattice is final: no fallback.
--   F4     a fallback cut short by the shared cap leaves the lattice's
--          "no path" (and its cap_hit) as the answer.
--
--   G1-G3  the three goals past the gap are found within 7", each a valid
--          witness (every segment passes LoE + the swept base, every waypoint
--          is a legal base).
--   R1     a destination through the 0.93" gap on the other side (between the
--          husk and the closed-side tall region) stays refused.
--   D1     determinism: the same board gives the same path.
--   S1/S2  per ring: a 0.05" slot centred 0.125" (S1) / 0.25" (S2) off the
--          lattice column, between two tall walls; only that ring's offset
--          lands in it, and the route bends after the slot.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("phases")
require("movement")
require("geometry")
require("engagement")
require("combat")
require("terrain")
require("placement")
require("bridge")

-- The live fixture (world xz; Config.SCALE_FACTOR = 1, so inches).
local MOVER_R = 0.885826
local ORIGIN = { 7.468968, 1, -8.528158 }
local HUSK_POS = { 5.055664, 1, -7.320567 }
local HUSK_R = 0.590551
-- Astarian Pathways' two tall arms, as registered in the live game.
local OPEN_SIDE = {
    { 8.7808, -8.0191 },
    { 11.0519, -5.8735 },
    { 10.0799, -4.8741 },
    { 9.5971, -4.8221 },
    { 7.5630, -6.8713 },
    { 8.7877, -8.0122 },
}
local CLOSED_SIDE = {
    { 6.9478, -9.8390 },
    { 5.7718, -8.6636 },
    { 3.6961, -10.7686 },
    { 4.3591, -11.5840 },
    { 4.6899, -11.8728 },
    { 4.9695, -11.8607 },
    { 6.9618, -9.8391 },
}
local KINDS = { tall = true, short = true }

local function setup()
    _tts_mock.snapshot()
    State.init()
    Terrain.reset()
    _G.printToAll = function() end
    State.add_test_unit({
        unit_id = "mover",
        position = { ORIGIN[1], ORIGIN[2], ORIGIN[3] },
        base_radius = MOVER_R,
        stats = { acc = 0, pow = "2/1", rng = 0, spd = 7, def = 3, hp = 5 },
    })
    State.husks.husk_1 = {
        guid = "husk_g1",
        position = { HUSK_POS[1], HUSK_POS[2], HUSK_POS[3] },
        active = true,
        base_radius = HUSK_R,
    }
    Terrain.register_terrain({
        guid = "astarian",
        card_name = "Astarian Pathways",
        position = { 7.434, 0, -8.437 },
        footprint = Geometry.make_footprint({ OPEN_SIDE, CLOSED_SIDE }, { 7.434, -8.437 }, 314.98),
        regions = { { kind = "tall", polygon = OPEN_SIDE }, { kind = "tall", polygon = CLOSED_SIDE } },
        skills = {},
    })
end

local function assert_witness(res, dest, max, origin, radius)
    origin, radius = origin or ORIGIN, radius or MOVER_R
    assert.is_table(res, "a route is found")
    local p = res.path
    assert.is_true(#p >= 3, "the route bends (the chord is blocked)")
    assert.is_near(origin[1], p[1][1], 1e-9)
    assert.is_near(origin[3], p[1][3], 1e-9)
    assert.is_near(dest[1], p[#p][1], 1e-9)
    assert.is_near(dest[3], p[#p][3], 1e-9)
    local total = 0
    for i = 1, #p - 1 do
        assert.is_true(Movement.has_loe(p[i], p[i + 1], { "guid_mover" }).clear, "segment " .. i .. " LoE")
        local clear, who = Movement.has_clear_charge_path(p[i], p[i + 1], radius, { mover = true })
        assert.is_true(clear, "segment " .. i .. " swept base blocked by " .. tostring(who))
        total = total + Movement.distance(p[i], p[i + 1])
    end
    for i = 2, #p - 1 do
        assert.is_true((Movement.base_in_bounds(p[i], radius)), "waypoint " .. i .. " in bounds")
        assert.is_false((Terrain.circle_overlaps_region(p[i], radius, KINDS)), "waypoint " .. i .. " off regions")
        assert.is_false((Movement.position_blocked_by_model(p[i], radius, { mover = true })), "waypoint " .. i)
    end
    assert.is_near(total, res.path_inches, 1e-6)
    assert.is_true(total <= max + 0.001, "path " .. total .. " within " .. max)
    return total
end

describe("S193 find_move_path: a bend after a gap narrower than the lattice pitch", function()
    before_each(setup)
    after_each(function()
        _tts_mock.restore()
    end)

    it("fixture: the chord to each goal is blocked and the hand path is legal", function()
        local _, wp = Movement._find_path_predicates(MOVER_R, "guid_mover", { mover = true })
        local seg = Movement._find_path_predicates(MOVER_R, "guid_mover", { mover = true })
        local hand = { ORIGIN, { 6.619, 1, -7.528 }, { 6.619, 1, -6.528 }, { 5.469, 1, -5.528 } }
        for i = 2, #hand do
            assert.is_true(wp(hand[i]), "hand waypoint " .. i)
            assert.is_true(seg(hand[i - 1], hand[i]), "hand segment " .. (i - 1))
        end
        for _, g in ipairs({ { 5.469, 1, -5.528 }, { 4.469, 1, -5.528 }, { 3.469, 1, -6.528 } }) do
            assert.is_false(seg(ORIGIN, g), "the chord is blocked")
        end
    end)

    for n, g in ipairs({ { 5.469, 1, -5.528 }, { 4.469, 1, -5.528 }, { 3.469, 1, -6.528 } }) do
        it("G" .. n .. ". the goal (" .. g[1] .. ", " .. g[3] .. ') is found within 7" at the default grid', function()
            local res, why = Movement.find_move_path("mover", g)
            assert.is_nil(why)
            assert_witness(res, g, 7)
            assert.is_false(Movement._last_path_stats.cap_hit)
        end)
    end

    it("G4. validate_move accepts the bent move (the door the live game refused)", function()
        local res = Movement.validate_move("mover", { 4.469, 1, -5.528 })
        assert.is_true(res.valid, tostring(res.reason))
    end)

    it('R1. a destination through the 0.93" gap (husk - closed-side arm) stays refused', function()
        for _, g in ipairs({ { 3.5, 1, -9.0 }, { 4.0, 1, -9.0 }, { 3.0, 1, -8.5 } }) do
            local res, why = Movement.find_move_path("mover", g)
            assert.is_nil(res, "no legal route to (" .. g[1] .. ", " .. g[3] .. ")")
            assert.are.equal("no path", why)
        end
    end)

    it("P1. the core test prunes the probe: raw waypoint checks on the live board stay bounded", function()
        -- Every waypoint predicate find_move_path builds (the search's and the
        -- core's) is counted on its raw, unmemoised evaluations.
        local real = Movement._find_path_predicates
        local calls = 0
        Movement._find_path_predicates = function(...)
            local seg, wp = real(...)
            return seg, function(p)
                calls = calls + 1
                return wp(p)
            end
        end
        local found = Movement.find_move_path("mover", { 3.469, 1, -6.528 })
        local refused = Movement.find_move_path("mover", { 3.5, 1, -9.0 })
        Movement._find_path_predicates = real
        assert.is_table(found)
        assert.is_nil(refused)
        -- measured: 777 with the core test, 1327 without it
        assert.is_true(calls <= 900, "raw waypoint checks " .. calls)
    end)

    it("F1. a route the lattice finds is untouched: no fallback ran", function()
        -- round the open-side arm: the lattice reaches it
        local res = Movement.find_move_path("mover", { 6.5, 1, -8.0 }, { skip_chord = true })
        assert.is_table(res)
        assert.is_nil(Movement._last_path_stats.subcell)
        assert.are.equal(1, Movement._last_path_stats.passes)
    end)

    it("F2. the owner's goals are found by the fallback, after one lattice pass", function()
        local res = Movement.find_move_path("mover", { 3.469, 1, -6.528 })
        assert.is_table(res)
        assert.are.equal("found", Movement._last_path_stats.subcell)
        assert.are.equal(2, Movement._last_path_stats.passes)
        -- measured: 12 lattice + 26 fallback expansions, one budget
        assert.are.equal(38, Movement._last_path_stats.expansions)
        local refused, why = Movement.find_move_path("mover", { 3.5, 1, -9.0 })
        assert.is_nil(refused)
        assert.are.equal("no path", why)
        assert.are.equal("no path", Movement._last_path_stats.subcell)
    end)

    it("F4. a fallback cut short by the shared cap leaves the lattice's 'no path'", function()
        -- the lattice pass refuses in 12 expansions; 20 leaves the fallback too few
        local res, why = Movement.find_move_path("mover", { 3.469, 1, -6.528 }, { node_cap = 20 })
        assert.is_nil(res)
        assert.are.equal("no path", why)
        assert.are.equal("node cap", Movement._last_path_stats.subcell)
        assert.is_false(Movement._last_path_stats.cap_hit)
        assert.are.equal(21, Movement._last_path_stats.expansions)
        local v = Movement.validate_move("mover", { 3.469, 1, -6.528 }, { node_cap = 20 })
        assert.is_false(v.valid)
        assert.is_truthy(string.find(v.reason, 'no path within 7"', 1, true), v.reason)
    end)

    it("F3. a lattice 'node cap' is final: no fallback", function()
        local res, why = Movement.find_move_path("mover", { 3.469, 1, -6.528 }, { node_cap = 3 })
        assert.is_nil(res)
        assert.are.equal("node cap", why)
        assert.is_true(Movement._last_path_stats.cap_hit)
        assert.is_nil(Movement._last_path_stats.subcell)
        assert.are.equal(1, Movement._last_path_stats.passes)
        assert.are.equal(4, Movement._last_path_stats.expansions)
    end)

    it("D1. deterministic: the same board gives the same path", function()
        local g = { 3.469, 1, -6.528 }
        local a = Movement.find_move_path("mover", g)
        local b = Movement.find_move_path("mover", g)
        assert.are.equal(#a.path, #b.path)
        for i = 1, #a.path do
            assert.are.equal(a.path[i][1], b.path[i][1])
            assert.are.equal(a.path[i][3], b.path[i][3])
        end
        assert.are.equal(a.path_inches, b.path_inches)
    end)

    for n, xs in ipairs({ 0.125, 0.25 }) do
        it("S" .. n .. '. a bend after a 0.05" slot ' .. xs .. '" off the lattice column', function()
            State.init()
            Terrain.reset()
            State.add_test_unit({
                unit_id = "mover",
                position = { 0, 1, 0 },
                base_radius = 0.5,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 8, def = 3, hp = 5 },
            })
            local function wall(guid, x0, x1)
                local poly = { { x0, 1.6 }, { x1, 1.6 }, { x1, 3.4 }, { x0, 3.4 } }
                Terrain.register_terrain({
                    guid = guid,
                    card_name = guid,
                    position = { (x0 + x1) / 2, 0, 2.5 },
                    footprint = Geometry.make_footprint({ poly }, { (x0 + x1) / 2, 2.5 }, 0),
                    regions = { { kind = "tall", polygon = poly } },
                    skills = {},
                })
            end
            wall("left", -4, xs - 0.525)
            wall("right", xs + 0.525, 4)
            local dest = { 1.5, 1, 5.0 }
            local res, why = Movement.find_move_path("mover", dest)
            assert.is_nil(why)
            assert_witness(res, dest, 8, { 0, 1, 0 }, 0.5)
        end)
    end
end)
