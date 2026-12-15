-- S246: a charge may sidestep an obstacle while its base stays on the traced
-- line of sight.
--
-- Authority. July 2026 rulebook p12, Charge: "the charging unit must have LoS
-- to any point of the target's base. The charging unit can slightly adjust its
-- movement along the way to avoid obstacles as long as the unit's base does
-- not leave the traced LoS trajectory. If the charging unit's base is unable
-- to reach the target without leaving the traced LoS, then the unit cannot
-- make a charge against that enemy." Charge Example 1: "1. Trace LoS from
-- Sigrith's center to any point on the Deadeye Archer's base. 2. Maneuver her
-- unit around the Prowler, making sure that Sigrith's base is still inside the
-- traced LoS trajectory."
--
-- WHAT WAS WRONG. Movement.validate_charge_destination's clause 2 asked for ONE
-- straight swept lane from the charger to the landing. A third unit whose base
-- clipped that lane from one side refused the charge, though the charger could
-- sidestep (its base still touching the traced line), pass it and engage.
--
-- WHAT THIS PINS.
--   R. the reported case is legal with a route; every vertex is within the
--      charger's radius of a traced line with clear LoS; every leg is clear;
--   N. the refusals keep today's exact result: no room either side, a dodge
--      that needs more than the base radius, a route over 2 x SPD, no clear
--      LoS line on the side the dodge needs, a flank landing;
--   S. a clear straight charge returns exactly today's result (no route);
--   T. a terrain piece as the blocker;
--   W. more than one obstacle: a weave is legal, a closed corridor and an
--      over-long weave are refused, a waypoint never leaves the battlefield;
--   X. the executor walks the route, the Hazardous handler sees its legs, and
--      the 2 x SPD re-measure measures the route;
--   B. the sweep-count bound.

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
require("effects.templates")
require("effects.resolution")
require("actions")
require("endgame")
require("effects.spells")
require("effects.spells_swift")
require("effects.legacies")
require("effects.skills")
require("terrain")
require("placement")
require("hud_compat")
require("bridge")
require("ui")
require("setup")
require("setup_compat")
require("test_harness")
require("main")

local PRISTINE_EVENTS = Events.snapshot()

local function reset_all()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Templates.reset()
    Terrain.reset()
    Spells.reset()
    SpellsSwift.reset()
    if APSkills and APSkills.reset then
        APSkills.reset()
    end
    if Legacies and Legacies.reset then
        Legacies.reset()
    end
    if ResolutionStack and ResolutionStack.reset then
        ResolutionStack.reset()
    end
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    Combat._die_override = 20
    Combat._die_override_persist = true
    Phases._action_mode = nil
    Phases._move_continuation = nil
    Actions._saved_activation = nil
    Phases.reset_reprompt_bounds()
    Bridge._base_radius_cache = {}
    State.husks = {}
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
end

local saved = {}
local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    stub(_G, "printToAll", function() end)
end)

after_each(function()
    for i = #saved, 1, -1 do
        local s = saved[i]
        s.tbl[s.key] = s.val
    end
    saved = {}
    Combat._die_override = nil
    Combat._die_override_persist = false
    _tts_mock.restore()
end)

local SOLDIER = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 20 }
local R = 0.75 -- every base (the headless fallback radius, Movement.base_radius_of)

local function unit(id, owner, pos, opts)
    opts = opts or {}
    State.add_test_unit({
        unit_id = id,
        card_name = opts.card_name or id,
        owner = owner,
        position = pos,
        guid = "standee_" .. id,
        max_health = 20,
        health = 20,
        stats = opts.stats or SOLDIER,
        skills = opts.skills or {},
        base_radius = opts.base_radius or R,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

---A rectangle piece: x in [x0, x1], z in [z0, z1]; `kind` makes it an
---obstacle region (tall / short); `skills` its card skills.
local function rect_terrain(opts)
    local poly = { { opts.x0, opts.z0 }, { opts.x1, opts.z0 }, { opts.x1, opts.z1 }, { opts.x0, opts.z1 } }
    local cx, cz = (opts.x0 + opts.x1) / 2, (opts.z0 + opts.z1) / 2
    Terrain.register_terrain({
        guid = opts.guid,
        card_name = opts.card_name or opts.guid,
        position = { cx, 0, cz },
        footprint = Geometry.make_footprint({ poly }, { cx, cz }, 0),
        regions = opts.kind and { { kind = opts.kind, polygon = poly } } or nil,
        skills = opts.skills or {},
    })
    return State.terrain_pieces[#State.terrain_pieces]
end

-- Charger C at the origin, target T at x = 8 (rim 6.5"); the straight-in
-- base-contact landing D is 6.49" along the line (rim gap 0.01").
local D = { 6.49, 1, 0 }
local function board()
    unit("C", "player1", { 0, 1, 0 })
    unit("T", "player2", { 8, 1, 0 })
end

local function straight_clear(dest)
    return (Movement.has_clear_charge_path(State.units.C.position, dest, R, { C = true, T = true }))
end

---Is there a traced line -- O to a point P of T's base with clear LoS (the
---declaration's exclusions) -- that every vertex of `path` is within the
---charger's radius of? Sampled independently of the engine's own five lines.
local function on_some_traced_line(path)
    local o = State.units.C.position
    local t = State.units.T.position
    for k = -40, 40 do
        local p = { t[1], 1, t[3] + R * k / 40 }
        local los = Movement.has_los(o, p, { "standee_C", "standee_T" })
        if los.clear then
            local all = true
            for i = 2, #path do
                if Movement.segment_point_distance_inches(o, p, path[i]) > R + Movement.CHARGE_TRAJECTORY_SLACK then
                    all = false
                    break
                end
            end
            if all then
                return true
            end
        end
    end
    return false
end

local function route_length(path)
    local len = 0
    for i = 1, #path - 1 do
        len = len + Movement.to_inches(Movement.distance(path[i], path[i + 1]))
    end
    return len
end

-- =========================================================================
-- R. The reported case
-- =========================================================================

describe("S246 R: a third unit clipping the lane from one side", function()
    local function fixture()
        board()
        -- an ally 1.3" off the line: its base clips the swept lane by 0.2"
        unit("B", "player1", { 4, 1, 1.3 })
        assert.is_false(straight_clear(D), "fixture: B clips the straight lane")
        assert.is_true(
            Movement.validate_charge("C", "T").valid,
            "fixture: the charge is declared (LoS, range, not engaged)"
        )
    end

    it("R1. the landing is legal with a route round B", function()
        fixture()
        local res = Movement.validate_charge_destination("C", "T", D)
        assert.is_true(res.valid, tostring(res.reason))
        assert.is_table(res.path)
        assert.is_true(#res.path >= 3, "at least one waypoint")
        -- string-pulled: a few legs, not one per grid column
        assert.is_true(#res.path <= 4, "legs: " .. (#res.path - 1))
        assert.are.equal(0, res.path[1][1])
        assert.are.equal(0, res.path[1][3])
        assert.is_near(D[1], res.path[#res.path][1], 1e-9)
        assert.is_near(D[3], res.path[#res.path][3], 1e-9)
        assert.is_near(route_length(res.path), res.path_inches, 1e-9)
    end)

    it("R2. every vertex is within the base radius of a traced line with clear LoS", function()
        fixture()
        local res = Movement.validate_charge_destination("C", "T", D)
        assert.is_true(res.valid, tostring(res.reason))
        assert.is_true(on_some_traced_line(res.path))
    end)

    it("R3. every leg's swept base is clear, none crosses the target, the route is within 2 x SPD", function()
        fixture()
        local res = Movement.validate_charge_destination("C", "T", D)
        assert.is_true(res.valid, tostring(res.reason))
        for i = 1, #res.path - 1 do
            local ok, who = Movement.has_clear_charge_path(res.path[i], res.path[i + 1], R, { C = true, T = true })
            assert.is_true(ok, "leg " .. i .. " blocked by " .. tostring(who))
            local approach =
                Movement.segment_point_distance_inches(res.path[i], res.path[i + 1], State.units.T.position)
            assert.is_true(approach >= R + R - Config.PLACEMENT_AUTOCORRECT_TOLERANCE - 0.001)
        end
        assert.is_true(route_length(res.path) <= 8 + 0.001)
    end)

    it("R4. the door, Frenzied's 'if able' and the landing picker all accept the straight-in landing", function()
        fixture()
        local dest = Movement.charge_door_landing("C", "T")
        assert.is_table(dest)
        assert.is_true(Movement.can_charge_any("C"))
        local land = Phases._charge_landing("C", "T", dest)
        assert.is_true(land.valid, tostring(land.reason))
        assert.is_table(land.path)
        assert.is_table(Movement.charge_route("C", "T", dest))
    end)
end)

-- =========================================================================
-- N. Refusals keep today's result
-- =========================================================================

describe("S246 N: no legal dodge, today's refusal unchanged", function()
    it("N1. a blocker on the lane with a unit on the other side: no room, today's exact refusal", function()
        board()
        unit("U1", "player1", { 4, 1, 1.0 })
        unit("U2", "player1", { 4, 1, -1.6 })
        assert.is_false(straight_clear(D), "fixture: U1 clips the straight lane")
        assert.is_true(Movement.validate_charge("C", "T").valid, "fixture: the charge is declared")
        local res = Movement.validate_charge_destination("C", "T", D)
        assert.are.same({
            valid = false,
            reason = "could not draw straight line to the point you chose (blocked by U1)",
            blocker = "U1",
            path_blocked = true,
        }, res)
    end)

    it("N2. a dodge that needs more than the base radius (short terrain across the line): refused", function()
        board()
        -- a SHORT region (blocks movement, not sight) 2" wide across the line
        rect_terrain({ guid = "ledge", card_name = "Low Ledge", x0 = 3.5, x1 = 4.5, z0 = -1, z1 = 1, kind = "short" })
        assert.is_true(Movement.validate_charge("C", "T").valid, "fixture: sight is not blocked by short terrain")
        local res = Movement.validate_charge_destination("C", "T", D)
        assert.are.same({
            valid = false,
            reason = "could not draw straight line to the point you chose (blocked by Low Ledge)",
            blocker = "Low Ledge",
            path_blocked = true,
            terrain_blocker = "ledge",
        }, res)
    end)

    it("N2b. the same ledge with room to run (SPD 6): still refused, a route may not leave the corridor", function()
        board()
        State.units.C.stats = { acc = 0, pow = "2/1", rng = 0, spd = 6, def = 3, hp = 20 }
        rect_terrain({ guid = "ledge", card_name = "Low Ledge", x0 = 3.5, x1 = 4.5, z0 = -1, z1 = 1, kind = "short" })
        local res = Movement.validate_charge_destination("C", "T", D)
        assert.is_false(res.valid)
        assert.are.equal("could not draw straight line to the point you chose (blocked by Low Ledge)", res.reason)
    end)

    it("N6. a landing inside the target's base is not reached by a route either (clause 3, per leg)", function()
        board()
        unit("B", "player1", { 4, 1, 1.3 })
        -- 0.8" from the target's centre: through it, by more than the 0.5" tolerance
        local inside = { 7.2, 1, 0 }
        assert.is_true(
            Movement.on_charge_trajectory(State.units.C.position, inside, State.units.T),
            "fixture: on the traced line (clause 3b passes)"
        )
        local res = Movement.validate_charge_destination("C", "T", inside)
        assert.is_false(res.valid)
        assert.are.equal("could not draw straight line to the point you chose (blocked by B)", res.reason)
    end)

    it("N3. a dodge route longer than 2 x SPD: refused", function()
        board()
        unit("B", "player1", { 4, 1, 1.3 })
        -- SPD 3.25: 2 x SPD = 6.5 -- the straight 6.49" fits, every route round B does not
        State.units.C.stats = { acc = 0, pow = "2/1", rng = 0, spd = 3.25, def = 3, hp = 20 }
        local res = Movement.validate_charge_destination("C", "T", D)
        assert.is_false(res.valid)
        assert.are.equal("could not draw straight line to the point you chose (blocked by B)", res.reason)
        assert.is_true(res.path_blocked)
        -- the same board at SPD 4 dodges (so the length is what refused it)
        State.units.C.stats = SOLDIER
        assert.is_true(Movement.validate_charge_destination("C", "T", D).valid)
    end)

    it("N4. no clear LoS line on the side the dodge needs: refused", function()
        -- The landing on the LOW side of the target. U above clips the
        -- straight lane but leaves the line to the target's top rim in sight;
        -- an Obscuring piece (no region: it blocks sight only, like the real
        -- region-free Deathshroud Mire) screens every line through the middle
        -- and the low side. The only lines in sight run too high for the
        -- landing to stay within the charger's radius of them.
        board()
        unit("U", "player1", { 4, 1, 1.16 })
        rect_terrain({
            guid = "mire",
            card_name = "Test Mire",
            x0 = 7.0,
            x1 = 7.2,
            z0 = -2,
            z1 = 0.45,
            skills = { { name = "Obscuring", level = 1 } },
        })
        -- the landing: base contact on a line to the target's low side
        local dz = -0.5
        local dx = 8 - math.sqrt((R + R + 0.01) ^ 2 - dz * dz)
        local dest = { dx, 1, dz }
        assert.is_true(Movement.validate_charge("C", "T").valid, "fixture: the top rim is in sight")
        assert.is_true(
            Movement.on_charge_trajectory(State.units.C.position, dest, State.units.T),
            "fixture: the landing is on a traced line (clause 3b)"
        )
        assert.is_false(straight_clear(dest), "fixture: U clips the straight lane")
        local res = Movement.validate_charge_destination("C", "T", dest)
        assert.is_false(res.valid)
        assert.are.equal("could not draw straight line to the point you chose (blocked by U)", res.reason)
        -- the same board without the mire: the low lines are in sight and the dodge is legal
        Terrain.reset()
        local ok = Movement.validate_charge_destination("C", "T", dest)
        assert.is_true(ok.valid, tostring(ok.reason))
    end)

    it("N5. a flank landing is still refused (clause 3b, the 2026-11-15 call), lane clear or blocked", function()
        board()
        -- beside the target, rim gap 0.01: off every traced line
        local flank = { 8, 1, -1.51 }
        local res = Movement.validate_charge_destination("C", "T", flank)
        assert.is_false(res.valid)
        assert.is_true(res.off_trajectory)
        -- a blocker in that lane: refused with the lane's reason, as before
        unit("B", "player1", { 4, 1, -2.2 })
        assert.is_false(straight_clear(flank), "fixture: B clips the flank lane")
        local blocked = Movement.validate_charge_destination("C", "T", flank)
        assert.is_false(blocked.valid)
        assert.are.equal("could not draw straight line to the point you chose (blocked by B)", blocked.reason)
    end)
end)

-- =========================================================================
-- S. A clear straight charge is exactly today's
-- =========================================================================

describe("S246 S: a clear straight lane", function()
    it("S1. returns { valid = true } with no route, and never searches", function()
        board()
        local calls = 0
        local orig = Movement.charge_dodge_route
        stub(Movement, "charge_dodge_route", function(...)
            calls = calls + 1
            return orig(...)
        end)
        local res = Movement.validate_charge_destination("C", "T", D)
        assert.are.same({ valid = true }, res)
        assert.are.equal(0, calls)
        local land = Phases._charge_landing("C", "T", D)
        assert.is_true(land.valid)
        assert.is_nil(land.path)
        assert.is_nil(Movement.charge_route("C", "T", D))
    end)

    it("S2. a flyer never searches (it skips the lane)", function()
        board()
        State.units.C.skills = { { name = "Flying", level = 1 } }
        EffectRegistry.register_unit_skills("C")
        unit("B", "player1", { 4, 1, 1.3 })
        local res = Movement.validate_charge_destination("C", "T", D)
        assert.are.same({ valid = true }, res)
    end)
end)

-- =========================================================================
-- T. Terrain as the blocker
-- =========================================================================

describe("S246 T: a terrain piece clipping the lane from one side", function()
    it("T1. short terrain clipping the top of the lane: the dodge passes below it", function()
        board()
        rect_terrain({ guid = "ledge", card_name = "Low Ledge", x0 = 3, x1 = 5, z0 = 0.5, z1 = 1.5, kind = "short" })
        assert.is_false(straight_clear(D), "fixture: the ledge clips the straight lane")
        local res = Movement.validate_charge_destination("C", "T", D)
        assert.is_true(res.valid, tostring(res.reason))
        assert.is_true(on_some_traced_line(res.path))
        for i = 1, #res.path - 1 do
            assert.is_true(
                (Movement.has_clear_charge_path(res.path[i], res.path[i + 1], R, { C = true, T = true })),
                "leg " .. i
            )
        end
    end)

    it("T2. a TALL piece clipping the lane: the dodge passes below it", function()
        board()
        rect_terrain({ guid = "rock", card_name = "Rock", x0 = 3, x1 = 5, z0 = 0.5, z1 = 1.5, kind = "tall" })
        assert.is_true(Movement.validate_charge("C", "T").valid, "fixture: the centre line is in sight")
        local res = Movement.validate_charge_destination("C", "T", D)
        assert.is_true(res.valid, tostring(res.reason))
    end)
end)

-- =========================================================================
-- X. The executor walks the route
-- =========================================================================

describe("S246 X: the executor", function()
    local function fixture()
        board()
        unit("B", "player1", { 4, 1, 1.3 })
        local ok = Actions.begin_activation("C")
        assert.is_true(ok and ok.valid or false, "fixture: the activation opens")
    end

    it("X1. the standee walks the route and on_move_resolved carries it", function()
        fixture()
        local expected = Movement.validate_charge_destination("C", "T", D).path
        assert.is_table(expected, "fixture: the landing has a route")
        local walked = nil
        stub(Bridge, "move_standee_along", function(_, _, path)
            walked = path
        end)
        local payload = nil
        Events.on("on_move_resolved", function(data)
            if data.unit_id == "C" then
                payload = data
            end
        end, { source_id = "s246_spy" })
        Phases._action_charge_execute("C", "T", D)
        assert.is_table(walked, "the standee walked a polyline")
        assert.are.same(expected, walked)
        assert.is_table(payload)
        assert.are.same(expected, payload.path)
        assert.is_near(D[1], State.units.C.position[1], 1e-9)
        assert.is_near(D[3], State.units.C.position[3], 1e-9)
        assert.is_true(Terrain._payload_path(payload) ~= nil, "the Hazardous handler trusts the witness path")
    end)

    it("X2. a Hazardous piece beside the dodge leg ticks; the chord would have missed it", function()
        fixture()
        local hz = rect_terrain({
            guid = "spikes",
            card_name = "Spikes",
            x0 = 3.0,
            x1 = 3.8,
            z0 = -1.6,
            z1 = -0.85,
            skills = { { name = "Hazardous", level = 3 } },
        })
        local path = Movement.validate_charge_destination("C", "T", D).path
        assert.is_table(path, "fixture: the landing has a route")
        assert.is_false(
            Terrain.base_path_enters_terrain(State.units.C.position, D, R, hz),
            "fixture: the straight chord misses the piece"
        )
        local crosses = false
        for i = 1, #path - 1 do
            crosses = crosses or Terrain.base_path_enters_terrain(path[i], path[i + 1], R, hz)
        end
        assert.is_true(crosses, "fixture: the route crosses the piece")
        local hp = State.units.C.health
        Phases._action_charge_execute("C", "T", D)
        assert.are.equal(hp - 3, State.units.C.health)
    end)

    it("X3. the door carries the route and its length (the 2 x SPD re-measure reads it)", function()
        board()
        unit("B", "player1", { 4, 1, 1.3 })
        local land = Phases._charge_landing("C", "T", D)
        assert.is_true(land.valid, tostring(land.reason))
        assert.is_table(land.path)
        assert.is_near(route_length(land.path), land.path_inches, 1e-9)
        assert.is_true(land.path_inches > 6.49, "longer than the chord")
        -- the re-measure reads path_inches: a route reported over 2 x SPD is refused
        local orig = Movement.validate_charge_destination
        stub(Movement, "validate_charge_destination", function(...)
            local r = orig(...)
            if r.valid and r.path then
                r.path_inches = 8.5
            end
            return r
        end)
        local over = Phases._charge_landing("C", "T", D)
        assert.is_false(over.valid)
        assert.are.equal('the landing exceeds 2xSPD (8.50" > 8.00")', over.reason)
    end)
end)

-- =========================================================================
-- W. More than one obstacle: the corridor search
-- =========================================================================

describe("S246 W: past more than one obstacle", function()
    -- A above the line near the start, B below it further on: neither side
    -- lane alone passes both, a weave (below A, then above B) does.
    local function weave_board()
        board()
        unit("A", "player1", { 2.5, 1, 1.2 })
        unit("B", "player1", { 4.8, 1, -1.2 })
        assert.is_false(straight_clear(D), "fixture: the straight lane is blocked")
        assert.is_true(Movement.validate_charge("C", "T").valid, "fixture: the charge is declared")
        -- fixture: a whole-way sidestep on either side of the centre line is blocked
        for _, s in ipairs({ -0.74, 0.74 }) do
            local a, b = { 0, 1, s }, { 6.49, 1, s }
            local clear = Movement.has_clear_charge_path(a, b, R, { C = true, T = true })
            assert.is_false(clear, "fixture: the side lane at " .. s .. " is blocked")
        end
    end

    it("W1. a weave left of the first and right of the second is accepted, every vertex in the corridor", function()
        weave_board()
        local res = Movement.validate_charge_destination("C", "T", D)
        assert.is_true(res.valid, tostring(res.reason))
        assert.is_true(#res.path >= 4, "two waypoints at least")
        assert.is_true(on_some_traced_line(res.path))
        local below, above = false, false
        for i = 2, #res.path - 1 do
            below = below or res.path[i][3] < 0
            above = above or res.path[i][3] > 0
        end
        assert.is_true(below and above, "the route weaves")
        for i = 1, #res.path - 1 do
            assert.is_true(
                (Movement.has_clear_charge_path(res.path[i], res.path[i + 1], R, { C = true, T = true })),
                "leg " .. i
            )
            -- forward only along the line
            assert.is_true(res.path[i + 1][1] > res.path[i][1])
        end
        assert.is_true(res.path_inches <= 8 + 0.001)
    end)

    it("W2. two blockers that close the corridor: today's refusal", function()
        board()
        -- A clips the lane from above; B, below and a little further on, does
        -- not touch the straight lane but closes every lane below A
        unit("A", "player1", { 3, 1, 1.0 })
        unit("B", "player1", { 3.6, 1, -1.6 })
        assert.is_true(Movement.validate_charge("C", "T").valid, "fixture: the charge is declared")
        assert.is_true(
            (Movement.has_clear_charge_path({ 0, 1, 0 }, D, R, { C = true, T = true, A = true })),
            "fixture: B alone leaves the straight lane clear"
        )
        local res = Movement.validate_charge_destination("C", "T", D)
        assert.are.same({
            valid = false,
            reason = "could not draw straight line to the point you chose (blocked by A)",
            blocker = "A",
            path_blocked = true,
        }, res)
    end)

    it("W3. a weave longer than 2 x SPD is refused", function()
        weave_board()
        local ok = Movement.validate_charge_destination("C", "T", D)
        assert.is_true(ok.valid, "fixture: the weave exists at SPD 4")
        assert.is_true(ok.path_inches > 6.5, "fixture: the weave is longer than 6.5")
        State.units.C.stats = { acc = 0, pow = "2/1", rng = 0, spd = 3.25, def = 3, hp = 20 }
        local res = Movement.validate_charge_destination("C", "T", D)
        assert.is_false(res.valid)
        assert.is_true(res.path_blocked)
    end)

    it("W4. a waypoint's base never leaves the battlefield (the edge is an obstacle, section 9.1)", function()
        -- along the top edge (z max 15): the only room past B is above the line,
        -- off the table
        unit("C", "player1", { -4, 1, 14.25 })
        unit("T", "player2", { 4, 1, 14.25 })
        unit("B", "player1", { 0, 1, 13.0 })
        local dest = { 2.49, 1, 14.25 }
        assert.is_true(Movement.validate_charge("C", "T").valid, "fixture: the charge is declared")
        local res = Movement.validate_charge_destination("C", "T", dest)
        assert.is_false(res.valid)
        assert.are.equal("could not draw straight line to the point you chose (blocked by B)", res.reason)
        -- the same board in the middle of the table: the dodge passes above B
        reset_all()
        unit("C", "player1", { -4, 1, 4.25 })
        unit("T", "player2", { 4, 1, 4.25 })
        unit("B", "player1", { 0, 1, 3.0 })
        assert.is_true(Movement.validate_charge_destination("C", "T", { 2.49, 1, 4.25 }).valid)
    end)
end)

-- =========================================================================
-- B. The bound
-- =========================================================================

---A refused landing on a crowded board: allies on both sides of the lane.
local function crowded()
    board()
    unit("U1", "player1", { 4, 1, 1.0 })
    unit("U2", "player1", { 4, 1, -1.6 })
    unit("U3", "player1", { 2, 1, -1.7 })
    unit("U4", "player1", { 2, 1, 1.75 })
    unit("U5", "player1", { 5.8, 1, -1.85 })
    unit("U6", "player1", { 5.8, 1, 1.85 })
end

describe("S246 B: the search is bounded", function()
    it(
        "B1. a refused multi-blocker landing: edge checks within the stated bound, the stub sees the same count",
        function()
            crowded()
            local res = Movement.validate_charge_destination("C", "T", D)
            assert.is_false(res.valid)
            local hoisted = Movement._charge_dodge_last.sweeps
            -- bound: 5 lines x 16 columns (2 x SPD / 0.5) x 5 nodes x 10 predecessors
            assert.is_true(hoisted <= 5 * 16 * 5 * 10, "edge checks: " .. hoisted)
            assert.is_true(Movement._charge_dodge_last.los <= #Movement.CHARGE_DODGE_POINTS)
            -- a replaced has_clear_charge_path is honoured (no hoist): one call per edge check
            local n = 0
            local orig = Movement.has_clear_charge_path
            stub(Movement, "has_clear_charge_path", function(...)
                n = n + 1
                return orig(...)
            end)
            local again = Movement.validate_charge_destination("C", "T", D)
            assert.are.same(res, again)
            assert.are.equal(1 + hoisted, n, "the straight lane plus one per edge check")
        end
    )

    it("B2. the safety cap stops the search: a cap of 0 refuses the reported case", function()
        board()
        unit("B", "player1", { 4, 1, 1.3 })
        local cap = Movement.CHARGE_DODGE_SWEEP_CAP
        Movement.CHARGE_DODGE_SWEEP_CAP = 0
        local ok, res = pcall(Movement.validate_charge_destination, "C", "T", D)
        Movement.CHARGE_DODGE_SWEEP_CAP = cap
        assert.is_true(ok, tostring(res))
        assert.is_false(res.valid)
        assert.is_true(Movement._charge_dodge_last.capped)
    end)

    it("B3. timing: a refused multi-blocker landing, 200 calls", function()
        crowded()
        local t0 = os.clock()
        for _ = 1, 200 do
            Movement.validate_charge_destination("C", "T", D)
        end
        local ms = (os.clock() - t0) * 1000 / 200
        -- generous (busted on a loaded machine); measured about 0.7 ms
        assert.is_true(ms < 25, string.format("%.2f ms per call", ms))
    end)
end)

-- =========================================================================
-- L. S248: the landing is judged by the BASE touching a traced line
-- =========================================================================

-- Owner call 2026-12-15 ("on par with the rulebook ... checking if the base
-- stays on LoS line"): Movement.charge_base_on_traced_line replaced S128's
-- centre-on-a-ray test at the landing. July 2026 rulebook p12, Charge: "The
-- charging unit can slightly adjust its movement along the way to avoid
-- obstacles as long as the unit's base does not leave the traced LoS
-- trajectory." Charge Example 2: the Mauler "can make it to the side of the
-- Shieldmage" but "cannot be positioned out of the traced LoS trajectory".

---A point `deg` degrees round `tpos` from the direction tpos -> `from`, `dist`
---inches from tpos (positive = counter-clockwise in x/z).
local function round_target(tpos, from, deg, dist)
    local a = math.atan2(from[3] - tpos[3], from[1] - tpos[1]) + math.rad(deg)
    return { tpos[1] + math.cos(a) * dist, 1, tpos[3] + math.sin(a) * dist }
end

---S248: `res.trace` is the traced line of an adjusted charge: two points, the
---first the charger's own position, the second on (or inside) the target's base.
local function assert_trace(res, cid, tid)
    assert.is_table(res.trace, "an adjusted charge carries its traced line")
    assert.are.equal(2, #res.trace)
    local c, t = State.units[cid], State.units[tid]
    assert.is_near(0, Movement.to_inches(Movement.distance(res.trace[1], c.position)), 1e-9)
    local rim = Movement.to_inches(Movement.distance(res.trace[2], t.position))
    assert.is_true(rim <= Movement.base_radius_of(t) + 1e-6, "P on the target's base: " .. rim)
end

describe("S248 L: the landing is judged by the base touching a traced line", function()
    local FAST = { acc = 0, pow = "2/1", rng = 0, spd = 6, def = 3, hp = 20 }

    it("L0. a plain straight-in landing carries no trace", function()
        board()
        assert.are.same({ valid = true }, Movement.validate_charge_destination("C", "T", D))
        local ok, line = Movement.charge_base_on_traced_line("C", State.units.C, "T", State.units.T, D, R)
        assert.is_true(ok)
        assert.is_nil(line)
    end)

    it("L1. a landing a little round the target's side (centre off every ray) is legal with a clear lane", function()
        board()
        -- 45 degrees round T, rim gap 0.01: the centre 1.22" off the ray through
        -- T's centre, the base 0.41" from the clear tangent line
        local dest = round_target(State.units.T.position, State.units.C.position, 45, R + R + 0.01)
        assert.is_false(
            Movement.on_charge_trajectory(State.units.C.position, dest, State.units.T),
            "fixture: the centre is off every ray to T's base (S128 refused it)"
        )
        assert.is_true(straight_clear(dest), "fixture: the straight lane is clear")
        local res = Movement.validate_charge_destination("C", "T", dest)
        assert.is_true(res.valid, tostring(res.reason))
        assert.is_nil(res.path, "the straight lane, no dodge")
        assert_trace(res, "C", "T")
        assert.is_true(Phases._charge_landing("C", "T", dest).valid)
    end)

    -- The owner's game of 2026-12-15 (inches, measured live): the charger and
    -- the target, and an enemy blocker standing 0.37" in front of the target,
    -- 0.35" off the centre line, so the straight-in landing is taken.
    local function owner_board()
        unit("C", "player1", { -4.82, 1, 2.89 }, { base_radius = 0.886, stats = FAST })
        unit("T", "player2", { 3.26, 1, 7.58 }, { base_radius = 1.181 })
        unit("B", "player2", { 1.26, 1, 6.82 }, { base_radius = 0.591 })
        Engagement.update()
        assert.is_true(Movement.validate_charge("C", "T").valid, "fixture: the charge is declared")
    end
    local OWNER_GAP = 0.886 + 1.181 + 0.01

    it("L2. the owner's board: the landings 40 and 45 degrees round, beside the blocker, are legal", function()
        owner_board()
        local t, c = State.units.T.position, State.units.C.position
        -- fixture: the straight-in landing overlaps the blocker
        local straight = round_target(t, c, 0, OWNER_GAP)
        assert.is_true(
            Movement.to_inches(Movement.distance(straight, State.units.B.position)) < 0.886 + 0.591,
            "fixture: B stands on the straight-in landing"
        )
        for _, deg in ipairs({ 40, 45 }) do
            local dest = round_target(t, c, deg, OWNER_GAP)
            -- the free side: the landing clear of B (gaps 0.28" and 0.45")
            local gap = Movement.to_inches(Movement.distance(dest, State.units.B.position)) - 0.886 - 0.591
            assert.is_true(gap > 0.2, "fixture: clear of B at " .. deg .. ": " .. gap)
            assert.is_false(
                Movement.on_charge_trajectory(c, dest, State.units.T),
                "fixture: the centre is off every ray at " .. deg
            )
            local res = Movement.validate_charge_destination("C", "T", dest)
            assert.is_true(res.valid, deg .. ": " .. tostring(res.reason))
            assert_trace(res, "C", "T")
            -- the base (0.886") touches that line
            assert.is_true(
                Movement.segment_point_distance_inches(res.trace[1], res.trace[2], dest) <= 0.886 + 0.01 + 1e-9
            )
            assert.is_true(Phases._charge_landing("C", "T", dest).valid, deg)
        end
        -- the other side (-40) is B's side: refused, but never as a flank
        local other = Movement.validate_charge_destination("C", "T", round_target(t, c, -40, OWNER_GAP))
        assert.is_false(other.valid)
        assert.is_falsy(other.off_trajectory, tostring(other.reason))
    end)

    it(
        "L3. a true flank (90 degrees round on the owner's board, base clear of both tangent lines) is refused",
        function()
            owner_board()
            local t, c = State.units.T.position, State.units.C.position
            local dest = round_target(t, c, 90, OWNER_GAP)
            -- fixture: the straight lane is clear, so the refusal is the trajectory's
            assert.is_true(
                (Movement.has_clear_charge_path(c, dest, 0.886, { C = true, T = true })),
                "fixture: the lane to the flank is clear"
            )
            local res = Movement.validate_charge_destination("C", "T", dest)
            assert.is_false(res.valid)
            assert.is_true(res.off_trajectory)
            assert.are.equal("T", res.blocker)
            assert.is_truthy(tostring(res.reason):find("(a charge cannot flank)", 1, true), tostring(res.reason))
            -- and on the plain board: 120 degrees round in base contact
            reset_all()
            board()
            local flank = round_target(State.units.T.position, State.units.C.position, 120, R + R + 0.01)
            assert.is_true(straight_clear(flank), "fixture: the lane to the flank is clear")
            local res2 = Movement.validate_charge_destination("C", "T", flank)
            assert.is_false(res2.valid)
            assert.is_true(res2.off_trajectory)
        end
    )

    it("L4. a landing whose base only touches lines whose sight is blocked is refused", function()
        -- L1's landing (on T's -z side), with a small unit B across every line
        -- to T's -z half at x = 4 (z -0.75..-0.15); the lines through T's
        -- centre and its +z side stay in sight, so the charge is still declared.
        board()
        local dest = round_target(State.units.T.position, State.units.C.position, 45, R + R + 0.01)
        local c, t = State.units.C, State.units.T
        assert.is_true((Movement.charge_base_on_traced_line("C", c, "T", t, dest, R)), "fixture: legal without B")
        unit("B", "player1", { 4, 1, -0.45 }, { base_radius = 0.3 })
        assert.is_true(Movement.validate_charge("C", "T").valid, "fixture: the charge is still declared")
        assert.is_false((Movement.charge_base_on_traced_line("C", c, "T", t, dest, R)))
        -- end to end: a flyer skips the lane sweep, so the landing check answers
        State.units.C.skills = { { name = "Flying", level = 1 } }
        EffectRegistry.register_unit_skills("C")
        local res = Movement.validate_charge_destination("C", "T", dest)
        assert.is_false(res.valid)
        assert.is_true(res.off_trajectory, tostring(res.reason))
        -- the same lines screened by a TALL piece instead of a unit
        reset_all()
        board()
        c, t = State.units.C, State.units.T
        rect_terrain({ guid = "post", card_name = "Post", x0 = 3.9, x1 = 4.1, z0 = -0.75, z1 = -0.15, kind = "tall" })
        assert.is_true(Movement.validate_charge("C", "T").valid, "fixture: the charge is still declared")
        assert.is_false((Movement.charge_base_on_traced_line("C", c, "T", t, dest, R)))
        -- and by an Obscuring piece (no region: sight only, the S246 N4 mire)
        reset_all()
        board()
        c, t = State.units.C, State.units.T
        rect_terrain({
            guid = "mire",
            card_name = "Test Mire",
            x0 = 3.9,
            x1 = 4.1,
            z0 = -0.75,
            z1 = -0.15,
            skills = { { name = "Obscuring", level = 1 } },
        })
        assert.is_true(Movement.validate_charge("C", "T").valid, "fixture: the charge is still declared")
        assert.is_false((Movement.charge_base_on_traced_line("C", c, "T", t, dest, R)))
        assert.is_false(Movement.validate_charge_destination("C", "T", dest).valid)
    end)
end)

describe("S247 M: the dodge search's answer is remembered within one query memo", function()
    -- Inside Tabletop Simulator the search costs about 0.1 s (measured on v20.0.6)
    -- and a bot asks the same one several times in one decision.
    local function scene()
        board()
        unit("B", "player2", { 4, 1, 0.9 }) -- clips the lane from one side: a dodge on the other
    end

    local function count_searches()
        local n = { 0 }
        local orig = Movement.charge_dodge_route
        stub(Movement, "charge_dodge_route", function(...)
            n[1] = n[1] + 1
            return orig(...)
        end)
        return n
    end

    it("M1. the same question twice searches once, and both answers are equal but not the same tables", function()
        scene()
        local n = count_searches()
        local plain = Movement.validate_charge_destination("C", "T", D)
        assert.is_true(plain.valid, tostring(plain.reason))
        assert.are.equal(1, n[1])
        assert.is_true(Movement.query_memo_open())
        local a = Movement.validate_charge_destination("C", "T", D)
        local b = Movement.validate_charge_destination("C", "T", D)
        Movement.query_memo_close()
        assert.are.equal(2, n[1]) -- one for `a`, none for `b`
        assert.are.same(plain, a)
        assert.are.same(plain, b)
        assert.are_not.equal(a.path, b.path)
        assert.are_not.equal(a.path[2], b.path[2])
        -- a caller that edits its route does not edit the next caller's
        a.path[2][1] = 99
        assert.are.same(plain.path, b.path)
    end)

    it("M2. a refusal is remembered too, with the straight lane's own refusal", function()
        board()
        unit("B1", "player2", { 4, 1, 0.9 })
        unit("B2", "player2", { 4, 1, -0.9 }) -- no room either side
        local n = count_searches()
        local plain = Movement.validate_charge_destination("C", "T", D)
        assert.is_false(plain.valid)
        assert.is_true(Movement.query_memo_open())
        local a = Movement.validate_charge_destination("C", "T", D)
        local b = Movement.validate_charge_destination("C", "T", D)
        Movement.query_memo_close()
        assert.are.equal(2, n[1])
        assert.are.same(plain, a)
        assert.are.same(plain, b)
    end)

    it("M3. another landing, another target and a moved blocker are searched again", function()
        scene()
        unit("T2", "player2", { 8, 1, 3 })
        local n = count_searches()
        assert.is_true(Movement.query_memo_open())
        local first = Movement.validate_charge_destination("C", "T", D)
        assert.is_true(first.valid)
        Movement.validate_charge_destination("C", "T", { 6.48, 1, 0 })
        local after_other_dest = n[1]
        assert.is_true(after_other_dest >= 2)
        -- the blocker steps aside: the board changed, so nothing remembered is used
        State.units.B.position = { 4, 1, 3 }
        local now = Movement.validate_charge_destination("C", "T", D)
        assert.is_true(now.valid)
        assert.is_nil(now.path) -- the straight lane is clear
        -- and steps back in front, closing the lane: searched afresh, not answered from before
        State.units.B.position = { 4, 1, 0 }
        unit("B3", "player2", { 4, 1, 1.5 })
        unit("B4", "player2", { 4, 1, -1.5 })
        local closed = Movement.validate_charge_destination("C", "T", D)
        Movement.query_memo_close()
        assert.is_false(closed.valid)
    end)

    it("M4. with no memo open every question searches (the door's check is never answered from a memo)", function()
        scene()
        local n = count_searches()
        Movement.validate_charge_destination("C", "T", D)
        Movement.validate_charge_destination("C", "T", D)
        assert.are.equal(2, n[1])
    end)
end)

-- =========================================================================
-- S248 V. The traced line is shown while an adjusted charge glides
-- =========================================================================
-- Owner, 2026-12-15: "draw LoS line, keep it and slide the unit to its target,
-- showcasing how LoS aligns with the movement, end movement and the LoS line
-- disappears -- this way players will see how charge was legal".

describe("S248 V: an adjusted charge shows its traced line", function()
    local function flashes()
        local calls = {}
        stub(Bridge, "charge_flash", function(uid, dest, state, _, _, path, trace)
            calls[#calls + 1] = { uid = uid, dest = dest, state = state, path = path, trace = trace }
        end)
        stub(Bridge, "move_standee_along", function() end)
        return calls
    end

    it("V1. a charge round a blocker flashes its lane with the route and the line (no click needed)", function()
        board()
        unit("B", "player1", { 4, 1, 1.3 })
        assert.is_true(Actions.begin_activation("C").valid)
        local want = Movement.validate_charge_destination("C", "T", D)
        assert.is_table(want.path, "fixture: a dodge route")
        assert.is_table(want.trace, "fixture: the route's traced line")
        local calls = flashes()
        local land = Phases._charge_landing("C", "T", D)
        assert.is_table(
            land.trace,
            "the landing step carries the line: valid=" .. tostring(land.valid) .. " reason=" .. tostring(land.reason)
        )
        local res = Phases._action_charge_execute("C", "T", D)
        assert.are.equal(1, #calls, "execute: " .. tostring(res and res.valid) .. " " .. tostring(res and res.reason))
        assert.are.equal("C", calls[1].uid)
        assert.are.equal("ok", calls[1].state)
        assert.are.same(want.path, calls[1].path)
        assert.are.same(want.trace, calls[1].trace)
        -- the line starts at the charger's centre and ends on the target's base
        assert.are.equal(0, calls[1].trace[1][1])
        assert.are.equal(0, calls[1].trace[1][3])
        local px, pz = calls[1].trace[2][1], calls[1].trace[2][3]
        assert.is_true(math.sqrt((px - 8) ^ 2 + pz ^ 2) <= R + 1e-6)
    end)

    it("V2. a plain straight-in charge flashes nothing by itself", function()
        board()
        assert.is_true(Actions.begin_activation("C").valid)
        local calls = flashes()
        Phases._action_charge_execute("C", "T", D)
        assert.are.equal(0, #calls)
        assert.is_near(D[1], State.units.C.position[1], 1e-9)
    end)

    it("V3. the flash draws the line in its own colour and drops it when cleared", function()
        _tts_mock.wait_time_defer(true) -- the flash ends on a timer; the mock would run it at once
        board()
        local trace = { { 0, 1, 0 }, { 8, 1, 0.7 } }
        Bridge.charge_flash("C", D, "ok", nil, nil, nil, trace)
        local found = 0
        for _, ln in ipairs(Bridge._charge_flash_lines("C")) do
            if ln.color == Bridge.CHARGE_TRACE_COLOR then
                found = found + 1
                assert.are.equal(0, ln.points[1][1])
                assert.are.equal(8, ln.points[2][1])
                assert.are.equal(0.7, ln.points[2][3])
            end
        end
        assert.are.equal(1, found)
        -- without a line: the lane only
        Bridge.charge_flash("C", D, "ok")
        local lane = Bridge._charge_flash_lines("C")
        assert.is_true(#lane >= 3, "the lane is still drawn")
        for _, ln in ipairs(lane) do
            assert.are_not.equal(Bridge.CHARGE_TRACE_COLOR, ln.color)
        end
        Bridge.charge_flash_clear()
        assert.are.same({}, Bridge._charge_flash_lines("C"))
    end)
end)
