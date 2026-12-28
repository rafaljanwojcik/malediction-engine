-- S359 (step 13 fault M20, game 000 p1, R1): "`move toward husk_4 all` crossed Hazardous 3 with no stop; no leg's
-- check carried `hazard`" -- was `Bot.hazard_cost` 0 for a walk the engine then charged?
--
-- No. The walk replayed on the game's own board (the logged piece: thundersteps' terrain_5 Noxious Fleshgardens at
-- (-2,0), yaw 0, its live-captured footprint from scripts/bot_match/terrain_fixture.lua, bounds equal to the logged
-- [-6.893, -3.554, 2.607, 3.696]; its three tall regions as logged; Boneclaw Raider's harness base 0.591", the
-- 1.2-scale model) gives, from the third leg's real start (-7.552, 0.26):
--   * the CHECKED point (-4.8705, 5.4922): Movement.validate_move walks round the piece (a 3-point route inside
--     SPD 6, S185), Bot.hazard_cost 0, the engine's Hazardous handler 0;
--   * the point the connector SENT (-4.765, 5.548), the listed menu option it snapped the typed point to (within
--     0.15" on each axis, scripts/agent_bridge/core.py): no dry route fits SPD 6, validate_move walks the chord,
--     Bot.hazard_cost 3, the engine's handler 3.
-- Prediction and engine agree on every path; the walk was charged because a different point was sent than the one
-- checked. These pin that agreement on this board.
--
-- Every fixture unit is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()
local FIXTURE = dofile("scripts/bot_match/terrain_fixture.lua")

local RAIDER = "Boneclaw Raider" -- SPD 6
local RAIDER_BASE = 0.591 -- scripts/bot_match/world.lua: measured live at model scale 1.2 (seeker_decks.lua)

-- game 000's logged tall regions of the piece (world coordinates)
local REGIONS = {
    {
        kind = "tall",
        polygon = {
            { -5.198, 1.732 },
            { -3.193, -0.317 },
            { -4.523, -1.378 },
            { -3.309, -1.961 },
            { -3.319, -2.377 },
            { -3.889, -2.606 },
            { -6.074, -1.701 },
            { -6.665, -0.889 },
            { -6.644, 0.109 },
            { -6.285, 1.17 },
            { -5.673, 1.607 },
            { -5.198, 1.742 },
        },
    },
    {
        kind = "tall",
        polygon = {
            { -2.021, 3.594 },
            { 0.048, 2.19 },
            { -0.047, 1.472 },
            { -0.902, 1.316 },
            { -2.19, 2.138 },
            { -2.844, 3.011 },
            { -2.285, 3.604 },
            { -2.042, 3.604 },
        },
    },
    {
        kind = "tall",
        polygon = {
            { 2.761, -0.671 },
            { 1.937, -1.971 },
            { 0.797, -2.252 },
            { 0.649, -1.68 },
            { 0.586, -1.264 },
            { 1.072, -0.817 },
            { 1.916, -0.13 },
            { 2.465, -0.005 },
            { 2.771, -0.661 },
        },
    },
}

local function hazard_level()
    for _, s in ipairs(CARD_DB["Noxious Fleshgardens"].skills or {}) do
        if s.name == "Hazardous" then
            return s.level
        end
    end
    error("fixture drift: Noxious Fleshgardens has no Hazardous")
end

local function place_piece()
    local fx = nil
    for _, e in ipairs(FIXTURE.thundersteps) do
        if e.key == "terrain_5" then
            fx = e
        end
    end
    assert(fx and fx.card_name == "Noxious Fleshgardens", "fixture drift: thundersteps terrain_5")
    local cx, cz = -2, 0
    local polys = {}
    for _, poly in ipairs(fx.polygons) do
        local pp = {}
        for _, v in ipairs(poly) do
            pp[#pp + 1] = { v[1] + cx, v[2] + cz }
        end
        polys[#polys + 1] = pp
    end
    Terrain.register_terrain({
        guid = "fleshgardens_big",
        card_name = "Noxious Fleshgardens",
        position = { cx, 0, cz },
        footprint = Geometry.make_footprint(polys, { cx, cz }, 0),
        regions = REGIONS,
        skills = { { name = "Hazardous", level = hazard_level() } },
    })
    local b = State.terrain_pieces[#State.terrain_pieces].footprint.bounds
    local logged = { -6.893, -3.554, 2.607, 3.696 }
    for i, v in ipairs({ b.min_x, b.min_z, b.max_x, b.max_z }) do
        assert(math.abs(v - logged[i]) < 1e-6, "PRECONDITION: the logged piece's bounds")
    end
end

local function raider_at(x, z)
    local stats = Bridge._map_card_stats(CARD_DB[RAIDER])
    State.add_test_unit({
        unit_id = "M1",
        owner = "player1",
        card_name = RAIDER,
        position = { x, 1.1, z },
        stats = stats,
        skills = {},
        max_health = stats.hp,
        health = stats.hp,
    })
    State.units.M1.base_radius = RAIDER_BASE
end

---What the engine's own on_move_resolved Hazardous handler charges for the move along `path`.
local function engine_charge(origin, dest, path)
    local charged = 0
    local real = Combat.apply_damage
    Combat.apply_damage = function(_, amount)
        charged = charged + amount
    end
    State.units.M1.position = dest
    local ok, err = pcall(Events.fire, "on_move_resolved", {
        unit_id = "M1",
        origin = origin,
        destination = dest,
        traversal = "base",
        path = path,
    })
    Combat.apply_damage = real
    State.units.M1.position = origin
    assert(ok, tostring(err))
    return charged
end

before_each(function()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Terrain.reset()
    State.current_activation = nil
    place_piece()
end)

after_each(function()
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

describe("S359 M20 -- Bot.hazard_cost is the engine's charge on game 000's third leg", function()
    local ORIGIN = { -7.552, 1.1, 0.26 }

    for _, case in ipairs({
        { name = "the checked point (-4.8705,5.4922)", dest = { -4.8705, 1.1, 5.4922 }, want = 0, pts = 3 },
        { name = "the sent option (-4.765,5.548)", dest = { -4.765, 1.1, 5.548 }, want = 3, pts = 2 },
    }) do
        it("HW. " .. case.name .. ": the predicted and the applied charge are both " .. case.want, function()
            raider_at(ORIGIN[1], ORIGIN[3])
            local v = Movement.validate_move("M1", case.dest)
            assert.is_true(v.valid, tostring(v.reason))
            assert.are.equal(case.pts, #v.path, "the engine's walked route (3 = round the piece, 2 = the chord)")
            local predicted = Bot.hazard_cost("M1", State.units.M1.position, v.path, case.dest)
            local applied = engine_charge(ORIGIN, case.dest, v.path)
            assert.are.equal(case.want, applied, "the engine's handler")
            assert.are.equal(applied, predicted, "Bot.hazard_cost on the same route")
        end)
    end

    it("HW3. the chord to the checked point would cross (the dry route is what keeps it at 0)", function()
        raider_at(ORIGIN[1], ORIGIN[3])
        local dest = { -4.8705, 1.1, 5.4922 }
        assert.are.equal(3, (Bot.hazard_cost("M1", State.units.M1.position, nil, dest)))
        assert.are.equal(3, engine_charge(ORIGIN, dest, nil))
    end)
end)
