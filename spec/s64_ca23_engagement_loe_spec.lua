-- S64 / audit CA-23 (+ CA-59): engagement is DISTANCE ONLY; LoE / LoS to a
-- UNIT is traced to ANY point of its base.
--
-- WHAT WAS WRONG. Engagement.update recorded a pair only when the two bases
-- were within 1" rim-to-rim AND Movement.has_loe(centre, centre) was clear.
-- game_rules.md section 14.6: "Units within 1" of an enemy are engaged with
-- that enemy" -- no LoE clause; the glossary (section 20) separates the two
-- explicitly: "Engaged: Within 1" of an enemy. (Melee attacks additionally
-- require LoE to the target.)" The clause bit in two geometries: a tall
-- PILLAR thinner than 1" between two bases, and -- far more often -- a
-- CORNER: two 1" bases around a tall region's corner, under 1" rim-to-rim
-- (0.81" in the fixture below), whose centre-to-centre line clips the corner
-- by a fraction of an inch. The corner
-- case is an engine artefact (CA-59, found while closing CA-23): section 8
-- traces LoE AND LoS "from the center of the originating unit's base to ANY
-- point on the target's base", and Movement.has_loe / has_los traced
-- centre-to-centre -- so the same corner refused a melee swing ("no line of
-- effect") and a shot or a charge declaration at a peeking target ("no line
-- of sight").
--
-- OWNER DECISIONS (S64 plan mode): the printed rule -- engaged = within 1"
-- rim-to-rim only (free hits stay LoE-gated at the attack: get_retaliators
-- filters through validate_melee_attack); LoE / LoS to a target UNIT is
-- traced to any point of its base (the centre line first -- nothing clear
-- today becomes blocked -- else 32 rim samples); LoE / LoS to a POINT (a move
-- or shift destination) stays the centre line (Tier Z owns the path).
--
-- WHAT THIS PINS.
--   N. Engagement.update: distance only; has_loe is never consulted.
--   A. Movement.has_loe_to_base / has_los_to_base: the fast path, the rim
--      samples, the radius guard, the Pinpoint opts and the exclude list on
--      every sample; the position-only primitives unchanged.
--   M. The three unit-target callers (melee LoE, ranged LoS, the charge
--      declaration) read the base variant.
--   R. One example per reader of the engaged set whose meaning changed.
--   F. Source fences.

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
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
end

-- Every standee measures R unless RADII names its guid. Bridge.within_rim /
-- rim_distance_inches read the standee (Bridge.get_base_radius), never the
-- unit's `base_radius` override, so both are set from the same table.
local R = 0.5
local RADII = {}
local ORIG_GET_BASE_RADIUS = Bridge.get_base_radius

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    RADII = {}
    Bridge.get_base_radius = function(guid)
        return RADII[guid] or R
    end
end)

after_each(function()
    Combat._die_override = nil
    Combat._die_override_persist = false
    Bridge.get_base_radius = ORIG_GET_BASE_RADIUS
    _tts_mock.restore()
end)

local SOLDIER = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 20 }
local SHOOTER = { acc = 0, pow = "2/1", rng = 10, spd = 4, def = 3, hp = 20 }

---@param id string
---@param owner string
---@param pos table
---@param opts table|nil
local function unit(id, owner, pos, opts)
    opts = opts or {}
    local r = opts.radius or R
    local guid = opts.guid or ("standee_" .. id)
    RADII[guid] = r
    State.add_test_unit({
        unit_id = id,
        card_name = opts.card_name or id,
        owner = owner,
        position = pos,
        guid = guid,
        max_health = opts.max_health or 20,
        health = opts.health or opts.max_health or 20,
        stats = opts.stats or SOLDIER,
        skills = opts.skills or {},
        base_radius = r,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

---An axis-aligned TALL rectangle: centre (cx, cz), half-extents hx / hz.
local function tall_rect(opts)
    local cx, cz = opts.center[1], opts.center[2]
    local hx, hz = opts.hx or 1.0, opts.hz or opts.hx or 1.0
    local poly = { { cx - hx, cz - hz }, { cx + hx, cz - hz }, { cx + hx, cz + hz }, { cx - hx, cz + hz } }
    Terrain.register_terrain({
        guid = opts.guid or "tall",
        card_name = opts.card_name or "Tall Test",
        position = { cx, 0, cz },
        footprint = Geometry.make_footprint({ poly }, { cx, cz }, 0),
        regions = { { kind = "tall", polygon = poly } },
        skills = {},
    })
    return State.terrain_pieces[#State.terrain_pieces]
end

-- The three geometries. Positions are TTS units = inches (Config.SCALE_FACTOR 1).
--   PILLAR: a 0.2" x 0.2" tall post at the origin between two 1" bases 0.5"
--           apart rim-to-rim (centres x = -0.75 / 0.75): the centre line hits
--           the post, a line to the top of the far base clears it.
--   WALL:   the same post stretched to 6" tall in z: every line is blocked.
--   CORNER: a 2" x 2" tall block occupying x 0..2, z -2..0 (its corner at the
--           origin). A at (-0.6, -0.8) sits west of it, B at (0.6, 0.55)
--           north of it: 0.81" rim-to-rim, and the centre line passes x = 0 at
--           z = -0.125 -- inside the block -- while the line to B's northern
--           rim point passes at z = +0.125, clear.
local function pillar()
    return tall_rect({ center = { 0, 0 }, hx = 0.1, hz = 0.1, guid = "pillar", card_name = "Pillar" })
end
local function wall()
    return tall_rect({ center = { 0, 0 }, hx = 0.1, hz = 3.0, guid = "wall", card_name = "Wall" })
end
local function corner_block()
    return tall_rect({ center = { 1.0, -1.0 }, hx = 1.0, hz = 1.0, guid = "corner", card_name = "Corner" })
end

local A_WALLED, B_WALLED = { -0.75, 1, 0 }, { 0.75, 1, 0 }
local A_CORNER, B_CORNER = { -0.6, 1, -0.8 }, { 0.6, 1, 0.55 }
-- A further south: the line to B's northern rim point clips the corner at
-- r 0.3 (passes x = 0 at z = -0.325 .. -0.09 for every rim point) and clears
-- it at r 0.5 (the north-western rim point passes at z = +0.2).
local A_FAR = { -0.6, 1, -1.5 }

local function walled_pair(owner_b)
    pillar()
    local a = unit("a", "player1", A_WALLED)
    local b = unit("b", owner_b or "player2", B_WALLED)
    return a, b
end

local function corner_pair()
    corner_block()
    local a = unit("a", "player1", A_CORNER)
    local b = unit("b", "player2", B_CORNER)
    return a, b
end

local function allow_activation(player_key)
    State.active_player = player_key
    State.activation_order = {
        last_player = (player_key == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
end

local function read_source(rel)
    local f = assert(io.open(rel, "r"))
    local s = f:read("*a")
    f:close()
    return s
end

local function strip_comments(src)
    local out = {}
    for line in (src .. "\n"):gmatch("(.-)\r?\n") do
        local code = line:gsub("%-%-.*$", "")
        table.insert(out, code)
    end
    return table.concat(out, "\n")
end

local function build_files()
    local files = {}
    for line in (read_source("lua/_build_order.txt") .. "\n"):gmatch("(.-)\r?\n") do
        local rel = line:gsub("^%s+", ""):gsub("%s+$", "")
        if rel ~= "" and rel ~= "test_harness.lua" then
            table.insert(files, "lua/" .. rel)
        end
    end
    return files
end

---Spy on the terrain tracer every line predicate ends in: records each
---(origin, target) traced. S65 (CA-14) deleted the Physics.cast ray layer
---these examples used to spy on; Terrain.segment_blocked_by_region is now the
---one call per traced line. Restored by _tts_mock.restore().
local function spy_traces()
    local calls = {}
    local orig = Terrain.segment_blocked_by_region
    Terrain.segment_blocked_by_region = function(a, b, kinds)
        table.insert(calls, { origin = a, target = b })
        return orig(a, b, kinds)
    end
    return calls
end

-- A7's fixture: A at (-2, 0) and B at (2, 0), 0.5" bases; a 0.2" tall post at
-- the origin blocks the centre line only -- the lines to B's rim pass x = 0
-- at 0.13" <= |z| <= 0.26" when they clear it; two 0.3" units at (0, +-0.4)
-- cover exactly that band (their discs reach z = +-0.1, touching the post).
local A_SCREENED, B_SCREENED = { -2, 1, 0 }, { 2, 1, 0 }
local function screened_pair()
    pillar()
    local a = unit("a", "player1", A_SCREENED)
    local b = unit("b", "player2", B_SCREENED)
    unit("p", "player2", { 0, 1, 0.4 }, { radius = 0.3 })
    unit("q", "player2", { 0, 1, -0.4 }, { radius = 0.3 })
    return a, b
end

-- =========================================================================
describe("S64 CA-23 N. engagement: within 1 inch, LoE to any point of the base (S123: RB p11)", function()
    it("N1. two enemies 0.5 inch apart across a tall pillar ARE engaged", function()
        local a, b = walled_pair()
        Engagement.update()
        assert.is_true(Engagement.is_engaged(a), "a is engaged")
        assert.is_true(Engagement.is_engaged(b), "b is engaged")
        assert.is_true(Engagement.is_engaged_with(a, b))
        -- the fixture: the centre line really is blocked
        assert.is_false(Movement.has_loe(A_WALLED, B_WALLED).clear, "fixture: the pillar blocks the centre line")
    end)

    it("N2. two enemies around a tall corner within 1 inch ARE engaged", function()
        local a, b = corner_pair()
        assert.is_false(Movement.has_loe(A_CORNER, B_CORNER).clear, "fixture: the centre line clips the corner")
        assert.is_true(Bridge.within_rim(a, b, Config.ENGAGEMENT_RANGE), "fixture: within 1 inch rim-to-rim")
        Engagement.update()
        assert.is_true(Engagement.is_engaged_with(a, b))
    end)

    it("N3. the same walled pair 1.2 inches apart is NOT engaged (the distance still rules)", function()
        pillar()
        local a = unit("a", "player1", { -1.1, 1, 0 })
        local b = unit("b", "player2", { 1.1, 1, 0 })
        Engagement.update()
        assert.is_false(Engagement.is_engaged(a))
        assert.is_false(Engagement.is_engaged(b))
    end)

    it("N4. two ALLIES across the pillar are not engaged (enemies only)", function()
        local a, b = walled_pair("player1")
        Engagement.update()
        assert.is_false(Engagement.is_engaged(a))
        assert.is_false(Engagement.is_engaged(b))
    end)

    it("N5. on_engagement_changed fires for the walled pair", function()
        local a, b = walled_pair()
        local added = nil
        Events.on("on_engagement_changed", function(data)
            added = data.added
        end)
        Engagement.update()
        assert.is_not_nil(added)
        assert.are.equal(1, #added)
        local pair = added[1]
        assert.is_true((pair[1] == a and pair[2] == b) or (pair[1] == b and pair[2] == a))
    end)

    -- AMENDED S123 (owner ruling 2026-11-15): engagement needs line of
    -- effect again (July 2026 RB p11: "Nearby enemy units (within 1") and
    -- line of effect (LoE) are considered engaged in melee combat."). N6
    -- asserted update never traced LoE; it now asserts update DOES trace it
    -- for the pair in reach -- and, to ANY point of the base (G32), still
    -- engages across the thin pillar (N1).
    it("N6. Engagement.update traces LoE for the pair in reach (S123)", function()
        walled_pair()
        local orig = Movement.has_loe
        local traced = 0
        Movement.has_loe = function(...)
            traced = traced + 1
            return orig(...)
        end
        local ok, err = pcall(Engagement.update)
        Movement.has_loe = orig
        assert.is_true(ok, tostring(err))
        assert.is_true(traced > 0, "LoE traced")
        assert.is_true(Engagement.is_engaged("a"))
    end)
end)

-- =========================================================================
describe("S64 CA-59 A. LoE / LoS to a base is traced to ANY point of it", function()
    it("A1. a clear centre line is clear at once -- no rim sampling", function()
        corner_block()
        local calls = 0
        local orig = Terrain.segment_blocked_by_region
        Terrain.segment_blocked_by_region = function(...)
            calls = calls + 1
            return orig(...)
        end
        -- both west of the block, nothing between them
        local res = Movement.has_loe_to_base({ -3, 1, 0 }, { -1.5, 1, 0 }, R, nil)
        Terrain.segment_blocked_by_region = orig
        assert.is_true(res.clear)
        assert.are.equal(1, calls, "the centre line is traced once and nothing else")
        assert.is_nil(res.via, "a centre-line clear carries no sample point")
    end)

    it("A2. the corner pair: the centre line is blocked, a rim point is visible -> clear, via that point", function()
        corner_block()
        local res = Movement.has_loe_to_base(A_CORNER, B_CORNER, R, nil)
        assert.is_true(res.clear)
        assert.is_table(res.via, "the sample point that cleared")
        assert.is_number(res.via[1])
        assert.is_number(res.via[2])
        -- the sample lies ON the target's rim
        local dx, dz = res.via[1] - B_CORNER[1], res.via[2] - B_CORNER[3]
        assert.is_near(R, math.sqrt(dx * dx + dz * dz), 0.001)
    end)

    it("A3. a wall wider than the base is still blocked, and reports the centre line's blockers", function()
        local w = wall()
        local res = Movement.has_loe_to_base(A_WALLED, B_WALLED, R, nil)
        assert.is_false(res.clear)
        assert.is_table(res.blockers)
        assert.are.equal(1, #res.blockers)
        assert.are.equal(w, res.blockers[1])
    end)

    it("A4. a thin pillar between two hugging bases does not hide the base", function()
        pillar()
        assert.is_false(Movement.has_loe(A_WALLED, B_WALLED).clear, "fixture: the centre line is blocked")
        assert.is_true(Movement.has_loe_to_base(A_WALLED, B_WALLED, R, nil).clear)
    end)

    it("A5. radius 0 / nil / NaN -> the centre line's answer (no samples)", function()
        pillar()
        assert.is_false(Movement.has_loe_to_base(A_WALLED, B_WALLED, 0, nil).clear)
        assert.is_false(Movement.has_loe_to_base(A_WALLED, B_WALLED, nil, nil).clear)
        assert.is_false(Movement.has_loe_to_base(A_WALLED, B_WALLED, 0 / 0, nil).clear)
        assert.is_false(Movement.has_loe_to_base(A_WALLED, B_WALLED, -1, nil).clear)
    end)

    it("A6. the radius is an INPUT: at r 0.3 the far corner pair is blocked, at r 0.5 it is clear", function()
        corner_block()
        assert.is_false(Movement.has_loe_to_base(A_FAR, B_CORNER, 0.3, nil).clear)
        assert.is_true(Movement.has_loe_to_base(A_FAR, B_CORNER, 0.5, nil).clear)
    end)

    it("A7. has_los_to_base: units screening every clearing sample block LoS unless opts.ignore_units", function()
        screened_pair()
        local ex = { "standee_a", "standee_b" }
        assert.is_false(Movement.has_los(A_SCREENED, B_SCREENED, ex).clear, "fixture: the post blocks the centre line")
        local all_four = { "standee_a", "standee_b", "standee_p", "standee_q" }
        assert.is_true(
            Movement.has_los_to_base(A_SCREENED, B_SCREENED, R, all_four).clear,
            "fixture: without the two units a rim sample clears the post"
        )
        local blocked = Movement.has_los_to_base(A_SCREENED, B_SCREENED, R, ex)
        assert.is_false(blocked.clear, "the units screen every clearing sample")
        local seen = Movement.has_los_to_base(A_SCREENED, B_SCREENED, R, ex, { ignore_units = true })
        assert.is_true(seen.clear, "Pinpoint sees past the units on the sample rays")
    end)

    it("A7b. has_los_to_base honours the exclude list on the sample rays too", function()
        screened_pair()
        assert.is_false(Movement.has_los_to_base(A_SCREENED, B_SCREENED, R, { "standee_a", "standee_b" }).clear)
        -- the centre line stays walled whatever is excluded: only a SAMPLE
        -- honouring the exclusion can clear
        assert.is_true(
            Movement.has_los_to_base(A_SCREENED, B_SCREENED, R, { "standee_a", "standee_b", "standee_p" }).clear,
            "with the northern screen excluded, a northern rim sample clears"
        )
    end)

    it("A7c. has_loe_to_base: a unit never blocks LoE, a tall region always does", function()
        local a = unit("a", "player1", { -4, 1, 0 })
        local b = unit("b", "player2", { 4, 1, 0 })
        unit("s", "player2", { 0, 1, 0 })
        local ex = { "standee_a", "standee_b" }
        local pa, pb = State.units[a].position, State.units[b].position
        assert.is_false(Movement.has_los_to_base(pa, pb, R, ex).clear, "fixture: the unit screens LoS")
        assert.is_true(
            Movement.has_loe_to_base(State.units[a].position, State.units[b].position, R, ex).clear,
            "units never block LoE"
        )
        State.units.s = nil
        wall()
        assert.is_false(
            Movement.has_loe_to_base(State.units[a].position, State.units[b].position, R, ex).clear,
            "a wall in every line"
        )
    end)

    it("A8. every sample line starts at the ORIGIN's centre and ends on the target's rim", function()
        corner_block()
        local calls = spy_traces()
        local res = Movement.has_loe_to_base(A_CORNER, B_CORNER, R, nil)
        assert.is_true(res.clear)
        assert.is_true(#calls >= 2, "the centre line and at least one sample were traced")
        for _, c in ipairs(calls) do
            assert.is_near(A_CORNER[1], c.origin[1], 1e-9)
            assert.is_near(A_CORNER[3], c.origin[3], 1e-9)
        end
        -- the last trace is the sample that cleared: its end point lies on the rim
        local last = calls[#calls]
        local dx, dz = last.target[1] - B_CORNER[1], last.target[3] - B_CORNER[3]
        assert.is_near(R, math.sqrt(dx * dx + dz * dz), 0.001)
    end)

    it("A9. the position-only primitives are unchanged: the corner pair's centre line stays blocked", function()
        corner_block()
        assert.is_false(Movement.has_loe(A_CORNER, B_CORNER).clear)
        assert.is_false(Movement.has_los(A_CORNER, B_CORNER).clear)
        assert.is_false(Movement.has_shift_los(A_CORNER, B_CORNER).clear)
    end)

    -- Verifier S64: the sample density and the angle set were unpinned (every
    -- fixture cleared at a cardinal point, so 32 -> 4 samples stayed green).
    it(
        "A10. a fully walled target traces the centre and exactly 32 rim points, one every 11.25 degrees from 0",
        function()
            wall()
            local calls = spy_traces()
            local res = Movement.has_loe_to_base(A_WALLED, B_WALLED, R, nil)
            assert.is_false(res.clear)
            assert.are.equal(33, #calls, "the centre line and 32 samples")
            local seen = {}
            for i = 2, #calls do
                local c = calls[i]
                local ex, ez = c.target[1], c.target[3]
                local deg = math.deg(math.atan2(ez - B_WALLED[3], ex - B_WALLED[1]))
                if deg < -0.001 then
                    deg = deg + 360
                end
                seen[math.floor(deg / 11.25 + 0.5)] = true
            end
            for k = 0, 31 do
                assert.is_true(seen[k] == true, "sample at " .. (k * 11.25) .. " degrees")
            end
        end
    )

    it("A11. a keyhole that only an off-cardinal rim point sees through is clear", function()
        -- a 0.15 inch slit at z 0.05..0.2 in a 0.2 inch wall at x = 0: from
        -- (-3, 0) the lines to the target's rim between ~15 and ~55 degrees
        -- pass through it; the cardinal points (0 / 90 / 180 / 270) do not.
        tall_rect({ center = { 0, -1.475 }, hx = 0.1, hz = 1.525, guid = "wall_s", card_name = "Wall S" })
        tall_rect({ center = { 0, 1.6 }, hx = 0.1, hz = 1.4, guid = "wall_n", card_name = "Wall N" })
        local a, b = { -3, 1, 0 }, { 3, 1, 0 }
        assert.is_false(Movement.has_loe(a, b).clear, "fixture: the centre line is walled")
        assert.is_false(Movement.has_loe(a, { 3, 1, 0.5 }).clear, "fixture: the 90-degree rim point is walled")
        assert.is_false(Movement.has_loe(a, { 2.5, 1, 0 }).clear, "fixture: the 180-degree rim point is walled")
        local res = Movement.has_loe_to_base(a, b, 0.5, nil)
        assert.is_true(res.clear)
        local deg = math.deg(math.atan2(res.via[2] - b[3], res.via[1] - b[1]))
        assert.is_true(deg > 11 and deg < 60, "cleared through the slit at " .. deg .. " degrees")
    end)
end)

-- =========================================================================
describe("S64 CA-59 M. the unit-target callers read the base variant", function()
    it("M1. a melee attack around the corner at 0.81 inch is valid", function()
        local a, b = corner_pair()
        local res = Combat.validate_melee_attack(a, b)
        assert.is_true(res.valid, tostring(res.reason))
    end)

    it("M2. a melee attack through a wall wider than the base is refused 'no line of effect'", function()
        wall()
        local a = unit("a", "player1", A_WALLED)
        local b = unit("b", "player2", B_WALLED)
        local res = Combat.validate_melee_attack(a, b)
        assert.is_false(res.valid)
        assert.are.equal("no line of effect", res.reason)
    end)

    it("M3. a ranged attack at a target peeking past the corner is valid", function()
        corner_block()
        local s = unit("s", "player1", { -3, 1, -4 }, { stats = SHOOTER })
        local t = unit("t", "player2", B_CORNER)
        assert.is_false(Movement.has_los({ -3, 1, -4 }, B_CORNER).clear, "fixture: the centre line clips the block")
        local res = Combat.validate_ranged_attack(s, t)
        assert.is_true(res.valid, tostring(res.reason))
    end)

    it("M4. a ranged attack through the wall is refused 'no line of sight'", function()
        wall()
        local s = unit("s", "player1", { -3, 1, 0 }, { stats = SHOOTER })
        local t = unit("t", "player2", { 3, 1, 0 })
        local res = Combat.validate_ranged_attack(s, t)
        assert.is_false(res.valid)
        assert.are.equal("no line of sight", res.reason)
    end)

    it("M5. Pinpoint still ignores a model in every line, not a wall", function()
        local s = unit("s", "player1", { -3, 1, 0 }, {
            stats = SHOOTER,
            skills = { { name = "Pinpoint", level = 1 } },
        })
        local t = unit("t", "player2", { 3, 1, 0 })
        -- S65 (CA-14): a real 0.5" unit at the origin screens every line to t
        unit("m", "player2", { 0, 1, 0 })
        assert.is_true(Combat.validate_ranged_attack(s, t).valid, "Pinpoint sees past a model")
        -- the control (the review): without Pinpoint the same model refuses
        State.units[s].skills = {}
        EffectRegistry.reset()
        EffectRegistry.register_unit_skills(s)
        assert.are.equal("no line of sight", Combat.validate_ranged_attack(s, t).reason)
        State.units[s].skills = { { name = "Pinpoint", level = 1 } }
        EffectRegistry.reset()
        EffectRegistry.register_unit_skills(s)
        State.units.m = nil
        wall()
        local res = Combat.validate_ranged_attack(s, t)
        assert.is_false(res.valid)
        assert.are.equal("no line of sight", res.reason)
    end)

    it("M6. a charge may be declared at a target peeking past the corner", function()
        corner_block()
        local c = unit("c", "player1", { -3, 1, -4 })
        local t = unit("t", "player2", B_CORNER)
        local res = Movement.validate_charge(c, t)
        assert.is_true(res.valid, tostring(res.reason))
    end)

    it("M7. the corner pair within 1 inch is engaged, so the charge is refused as such", function()
        local a, b = corner_pair()
        Engagement.update()
        local res = Movement.validate_charge(a, b)
        assert.is_false(res.valid)
        assert.are.equal("already engaged with target", res.reason)
    end)
end)

-- =========================================================================
-- Verifier S64: every unit in the spec measured R = 0.5, so a caller reading
-- the WRONG unit's radius stayed green. The unequal pair: A (-0.4, -0.8) with a
-- 0.2 inch base, B (0.6, 0.55) with a 0.5 inch base around the corner block --
-- 0.98 inch rim-to-rim (engaged), the centre line 0.26 inch inside the block;
-- B's north-western rim clears it at r 0.5, nothing clears it at r 0.2.
local A_SMALL = { -0.4, 1, -0.8 }
local function unequal_pair(opts_a, opts_b)
    corner_block()
    opts_a = opts_a or {}
    opts_b = opts_b or {}
    opts_a.radius = 0.2
    opts_b.radius = 0.5
    local a = unit("a", "player1", A_SMALL, opts_a)
    local b = unit("b", "player2", B_CORNER, opts_b)
    return a, b
end

describe("S64 CA-59 M2. each caller reads the TARGET's radius (unequal bases)", function()
    it("M1b. melee: the attacker's 0.2 inch base would be walled, the target's 0.5 inch base is seen", function()
        local a, b = unequal_pair()
        assert.is_false(Movement.has_loe_to_base(A_SMALL, B_CORNER, 0.2, nil).clear, "fixture: blocked at r 0.2")
        assert.is_true(Movement.has_loe_to_base(A_SMALL, B_CORNER, 0.5, nil).clear, "fixture: clear at r 0.5")
        assert.is_true(Bridge.within_rim(a, b, Config.MELEE_RANGE), "fixture: in reach")
        local res = Combat.validate_melee_attack(a, b)
        assert.is_true(res.valid, tostring(res.reason))
    end)

    it("M3b. ranged: the same pair, the target's radius", function()
        local s, t = unequal_pair({ stats = SHOOTER })
        local res = Combat.validate_ranged_attack(s, t)
        assert.is_true(res.valid, tostring(res.reason))
    end)

    it(
        "M6b. the charge declaration: a 0.3 inch charger sees a 0.5 inch target it could not at its own radius",
        function()
            corner_block()
            local c = unit("c", "player1", A_FAR, { radius = 0.3 })
            local t = unit("t", "player2", B_CORNER, { radius = 0.5 })
            assert.is_false(Movement.has_los_to_base(A_FAR, B_CORNER, 0.3, nil).clear, "fixture: blocked at r 0.3")
            Engagement.update()
            assert.is_false(Engagement.is_engaged_with(c, t), "fixture: 1.58 inch apart, not engaged")
            local res = Movement.validate_charge(c, t)
            assert.is_true(res.valid, tostring(res.reason))
        end
    )

    it(
        "M7b. an engaged pair no line reaches is refused 'already engaged with target', not 'no line of sight'",
        function()
            -- AMENDED S123 (owner ruling 2026-11-15): across a solid wall the
            -- pair is no longer engaged (RB p11), so the charge is refused by
            -- the line-of-sight term instead. The order still holds for an
            -- engaged pair (M7, the corner pair).
            wall()
            local a = unit("a", "player1", A_WALLED)
            local b = unit("b", "player2", B_WALLED)
            Engagement.update()
            assert.is_false(Engagement.is_engaged_with(a, b), "S123: not engaged across the wall")
            local res = Movement.validate_charge(a, b)
            assert.is_false(res.valid)
            assert.are_not.equal("already engaged with target", res.reason)
        end
    )

    it("R6d. Dire: the activating enemy's 0.5 inch base is what the source sees, not its own 0.2", function()
        local dire, a = unequal_pair({ skills = { { name = "Dire", level = 3 } } }, { max_health = 10 })
        -- the Dire bearer is player1 here; the activating enemy is player2's unit
        Engagement.update()
        assert.is_true(Engagement.is_engaged_with(dire, a), "fixture: engaged")
        allow_activation("player2")
        local res = Actions.begin_activation(a)
        assert.is_true(res and res.valid or false, tostring(res and res.reason))
        assert.are.equal(7, State.units[a].health)
    end)
end)

describe("S64 CA-23 R. the readers of the engaged set", function()
    it("R1. an enemy engaged across a WALL is offered NO free hit (LoE bites at the attack)", function()
        wall()
        local a = unit("a", "player1", A_WALLED)
        local b = unit("b", "player2", B_WALLED)
        Engagement.update()
        -- AMENDED S123 (owner ruling 2026-11-15): across a solid wall the pair
        -- is not engaged at all (RB p11 "...and line of effect (LoE) are
        -- considered engaged"), so no free hit is offered for that reason.
        assert.is_false(Engagement.is_engaged_with(a, b), "S123: not engaged across the wall")
        local rets = Engagement.get_retaliators(a, "move")
        assert.are.equal(0, #rets)
        assert.are.equal("no line of effect", Combat.validate_melee_attack(b, a).reason)
    end)

    it("R1b. an enemy engaged across a thin PILLAR is offered it (it sees the base's rim)", function()
        local a, b = walled_pair()
        Engagement.update()
        local rets = Engagement.get_retaliators(a, "move")
        assert.are.equal(1, #rets)
        assert.are.equal(b, rets[1])
    end)

    it("R2. a corner-engaged enemy IS offered the free hit", function()
        local a, b = corner_pair()
        Engagement.update()
        local rets = Engagement.get_retaliators(a, "move")
        assert.are.equal(1, #rets)
        assert.are.equal(b, rets[1])
    end)

    it("R3. a unit walled 0.5 inch from an enemy cannot anchor a reinforcement", function()
        State.round = 2
        local a = walled_pair()
        Engagement.update()
        -- the reinforcement point is west of a, rim 0.15 inch from it
        local res = Movement.validate_reinforcement({ -1.9, 1, 0 }, "player1", R)
        assert.is_false(res.valid)
        assert.is_truthy(res.reason:find("anchor", 1, true), res.reason)
        assert.is_not_nil(a)
    end)

    it("R3b. Rally lets the walled unit anchor it", function()
        State.round = 2
        pillar()
        unit("a", "player1", A_WALLED, { skills = { { name = "Rally", level = 1 } } })
        unit("b", "player2", B_WALLED)
        Engagement.update()
        local res = Movement.validate_reinforcement({ -1.9, 1, 0 }, "player1", R)
        assert.is_true(res.valid, tostring(res.reason))
    end)

    it("R4. a walled engaged unit cannot claim a relic from a husk", function()
        local a = walled_pair()
        Engagement.update()
        State.husks["h1"] = { position = { -0.75, 1, -1.6 }, active = true }
        local res = Endgame.can_claim_relic(a, "h1")
        assert.is_false(res.valid)
        assert.are.equal("unit is engaged", res.reason)
    end)

    it("R5. a walled engaged unit is not an equip target; a free ally is", function()
        local a = walled_pair()
        local free = unit("free", "player1", { 10, 1, 10 })
        Engagement.update()
        local got = Phases._get_equip_targets("player1", "Amulet of Vigor")
        local ids = {}
        for _, e in ipairs(got) do
            ids[e.unit_id] = true
        end
        assert.is_nil(ids[a])
        assert.is_true(ids[free] == true)
    end)

    it("R6. Dire ticks an enemy engaged across the pillar when it activates", function()
        pillar()
        unit("dire", "player2", B_WALLED, { skills = { { name = "Dire", level = 3 } } })
        local a = unit("a", "player1", A_WALLED, { max_health = 10 })
        Engagement.update()
        allow_activation("player1")
        local res = Actions.begin_activation(a)
        assert.is_true(res and res.valid or false, tostring(res and res.reason))
        assert.are.equal(7, State.units[a].health)
    end)

    it("R6b. Dire does NOT tick an enemy engaged across a solid WALL (section 8: abilities need LoE)", function()
        -- Review S64 MAJOR 1: the engagement clause was the aura's only LoE
        -- gate; with engagement distance-only the arm traces LoE itself.
        wall()
        unit("dire", "player2", B_WALLED, { skills = { { name = "Dire", level = 3 } } })
        local a = unit("a", "player1", A_WALLED, { max_health = 10 })
        Engagement.update()
        -- AMENDED S123 (owner ruling 2026-11-15): not engaged across the wall
        -- (RB p11); Dire still does not tick.
        assert.is_false(Engagement.is_engaged_with(a, "dire"), "S123: not engaged across the wall")
        allow_activation("player1")
        local res = Actions.begin_activation(a)
        assert.is_true(res and res.valid or false, tostring(res and res.reason))
        assert.are.equal(10, State.units[a].health)
    end)

    it("R6c. Draining Presence caps the AP of an enemy engaged across the pillar, not across the wall", function()
        pillar()
        unit("drain", "player2", B_WALLED, { skills = { { name = "Draining Presence", level = 1 } } })
        local a = unit("a", "player1", A_WALLED)
        Engagement.update()
        allow_activation("player1")
        local res = Actions.begin_activation(a)
        assert.is_true(res and res.valid or false, tostring(res and res.reason))
        assert.are.equal(1, State.current_activation.ap)
        Actions.end_activation()
        reset_all()
        RADII = {}
        wall()
        unit("drain", "player2", B_WALLED, { skills = { { name = "Draining Presence", level = 1 } } })
        a = unit("a", "player1", A_WALLED)
        Engagement.update()
        allow_activation("player1")
        res = Actions.begin_activation(a)
        assert.is_true(res and res.valid or false, tostring(res and res.reason))
        assert.are.equal(2, State.current_activation.ap)
    end)

    it("R7. a Frenzied unit engaged across the pillar is not forced to charge", function()
        pillar()
        local a = unit("a", "player1", A_WALLED, { skills = { { name = "Frenzied", level = 1 } } })
        unit("b", "player2", B_WALLED)
        unit("far", "player2", { -0.75, 1, 6 }) -- a chargeable enemy straight north
        Engagement.update()
        allow_activation("player1")
        local res = Actions.begin_activation(a)
        assert.is_true(res and res.valid or false, tostring(res and res.reason))
        assert.is_false(State.current_activation.frenzied_must_charge)
    end)

    it("R7b. control: without the walled enemy the same Frenzied unit must charge", function()
        pillar()
        local a = unit("a", "player1", A_WALLED, { skills = { { name = "Frenzied", level = 1 } } })
        unit("far", "player2", { -0.75, 1, 6 })
        Engagement.update()
        allow_activation("player1")
        local res = Actions.begin_activation(a)
        assert.is_true(res and res.valid or false, tostring(res and res.reason))
        assert.is_true(State.current_activation.frenzied_must_charge)
    end)

    it("R8. Pact of Demise offers the enemy engaged with the ally across the pillar", function()
        local a, b = walled_pair()
        Engagement.update()
        local slot = Spells.DEFINITIONS["Pact of Demise"].target_slots[2]
        assert.is_true(slot.candidate_filter(b, { a }))
    end)

    it("R9. Answer the Call offers the ally engaged across the pillar", function()
        local a = walled_pair()
        Engagement.update()
        local slot = Spells.DEFINITIONS["Answer the Call"].target_slots[2]
        assert.is_true(slot.candidate_filter(a))
    end)
end)

-- =========================================================================
describe("S64 F. source fences", function()
    it("F1. engagement.lua traces no line of effect", function()
        local src = strip_comments(read_source("lua/engagement.lua"))
        assert.is_nil(src:find("has_loe", 1, true))
        assert.is_nil(src:find("has_los", 1, true))
    end)

    -- A SOURCE fence, not a behavioural one (review S64 MINOR 2): it reads each
    -- `Movement.has_loe` / `has_los` reference up to its balanced closing
    -- parenthesis (multi-line calls included) and refuses one whose argument
    -- text names two `.position` fields or a `State.units[...]` lookup, and
    -- refuses a bare reference with no call (an alias). A call through a local
    -- copy of a position still slips past -- the M examples are the behavioural
    -- cover for the three unit-target callers.
    it(
        "F2. no production call traces LoE / LoS between two units' centres; exactly five sites use the base variant",
        function()
            local centre_calls = {}
            local aliases = {}
            local base_calls = 0
            for _, rel in ipairs(build_files()) do
                local src = strip_comments(read_source(rel))
                local pos = 1
                while true do
                    local s, e, name = src:find("Movement%.(has_lo[es][%w_]*)", pos)
                    if not s then
                        break
                    end
                    pos = e + 1
                    local after = src:sub(e + 1, e + 1)
                    if name == "has_loe" or name == "has_los" then
                        if after ~= "(" then
                            -- the one legitimate bare reference: the tracer handed to _trace_to_base
                            if not src:sub(math.max(1, s - 20), s - 1):find("_trace_to_base%($") then
                                table.insert(aliases, rel .. ": " .. src:sub(s, e + 20):gsub("\n", " "))
                            end
                        else
                            local depth, i = 0, e + 1
                            while i <= #src do
                                local ch = src:sub(i, i)
                                if ch == "(" then
                                    depth = depth + 1
                                elseif ch == ")" then
                                    depth = depth - 1
                                    if depth == 0 then
                                        break
                                    end
                                end
                                i = i + 1
                            end
                            local args = src:sub(e + 1, i)
                            local _, n_pos = args:gsub("%.position", "")
                            if n_pos >= 2 or args:find("State%.units%[") then
                                table.insert(centre_calls, rel .. ": " .. args:gsub("%s+", " "))
                            end
                        end
                    elseif (name == "has_loe_to_base" or name == "has_los_to_base") and after == "(" then
                        -- the two definitions in movement.lua are `function Movement.has_..._to_base(` lines
                        local line_start = (src:sub(1, s):match(".*\n()")) or 1
                        if not src:sub(line_start, s):find("^%s*function") then
                            base_calls = base_calls + 1
                        end
                    end
                end
            end
            assert.are.same({}, centre_calls)
            assert.are.same({}, aliases)

            -- S101b fix round: the other spellings of the tracer the pattern
            -- above cannot see -- `rawget(Movement, "has_los")`,
            -- `Movement["has_los"]`, a stored copy (`_stock_has_lo*`), the
            -- identity set that holds the stock function (`_LOS_STOCK`) and
            -- the hoisted rim trace, which spells the centre-line trace out
            -- -- are each allowed ONLY on the exact lines below (movement.lua),
            -- each exactly as often as listed. Reason: LOS_BASE_HOIST needs an
            -- identity test "is has_los still the stock function?"; nothing
            -- else may hold or call the centre-only tracer.
            local S182_FAN_TEST = 'if Movement.LOE_FAN and rawget(Movement, "has_loe") == Movement._stock_has_loe'
                .. " and Terrain and Terrain._fan_new then"
            local HOIST_DEF = "function Movement._los_to_base_hoisted("
                .. "origin_pos, target_pos, target_radius, exclude_guids, opts, get_xz, get_xyz)"
            local ALLOW = {
                -- the identity set's registration and its one reader
                ['[rawget(Movement, "has_los")] = "has_los",'] = 1,
                ['return stock[rawget(Movement, "has_los")] == "has_los"'] = 1,
                ["Movement._LOS_STOCK = {"] = 1,
                ["local stock = Movement._LOS_STOCK"] = 1,
                -- the hoist: its definition and its one caller, has_los_to_base
                [HOIST_DEF] = 1,
                ["return Movement._los_to_base_hoisted("] = 1,
                -- S182: the LoE fan's identity test "is has_loe still the stock function?" -- the stock copy,
                -- has_loe_to_base's test, and _path_env's listing of it (a replaced one is another environment)
                ['Movement._stock_has_loe = rawget(Movement, "has_loe")'] = 1,
                [S182_FAN_TEST] = 1,
                ['e[n] = rawget(Movement, "has_loe")'] = 1,
            }
            local PATTERNS = {
                "rawget%s*%(%s*Movement%s*,%s*[\"']has_lo[es]",
                "Movement%s*%[%s*[\"']has_lo[es]",
                "_stock_has_lo",
                "_LOS_STOCK",
                "_los_to_base_hoisted",
            }
            local seen_lines, strays = {}, {}
            for _, rel in ipairs(build_files()) do
                local src = strip_comments(read_source(rel))
                for line in (src .. "\n"):gmatch("(.-)\n") do
                    local code = line:gsub("^%s+", ""):gsub("%s+$", "")
                    for _, pat in ipairs(PATTERNS) do
                        if code:find(pat) then
                            if rel == "lua/movement.lua" and ALLOW[code] then
                                seen_lines[code] = (seen_lines[code] or 0) + 1
                            else
                                table.insert(strays, rel .. ": " .. code)
                            end
                            break
                        end
                    end
                end
            end
            assert.are.same({}, strays)
            for code, n in pairs(ALLOW) do
                assert.are.equal(n, seen_lines[code] or 0, "allow-listed line: " .. code)
            end

            -- S91 round 2 added a fifth site in the bot's charge door; S92
            -- (owner ruling 1) moved that trace into the engine: clause 5 of
            -- Movement.validate_charge_destination (LoE from the charge's
            -- landing to the target's base) replaces the bot's own call, so the
            -- count stays five with a different fifth site.
            -- S121: five more, all base-variant: July 2026 RB p11 "Whenever a
            -- spell, action, ability, or effect requires a measurement, it also
            -- requires LoE." -- Movement.units_in_loe (both directions, 2),
            -- Movement.unit_point_in_loe (both directions, 2) and the
            -- Necromancy / Call Spellbound summon ring (skills.lua, 1).
            assert.are.equal(
                10,
                base_calls,
                "melee LoE, ranged LoS, the charge declaration, the engaged-aura arm, the charge landing's LoE, "
                    .. "and S121's five measurement-LoE traces"
            )
        end
    )
end)
