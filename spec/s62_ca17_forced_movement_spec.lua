-- S62 / audit CA-17 (+ register B-17): forced movement STOPS ON CONTACT, a
-- PLACE needs room, and the three scripted deploy points read the bounds.
--
-- WHAT WAS WRONG (CA-17). game_rules.md §14.5: forced moves "still respect
-- obstacles"; a push or pull is "traced along a straight line through both
-- units' centres -- if the pushed/pulled unit contacts any obstacle, movement
-- stops immediately"; a place or swap "uses the model's centremost point; if
-- no room for the base, the owner places it at the nearest valid point". §9.1:
-- every unit and husk, tall and short terrain and anything outside the
-- battlefield are obstacles. Movement.force_push scaled a direction by the
-- full distance and clamped the CENTRE to the bounds (a base could end hanging
-- r over the edge); force_pull capped at the target minus a standoff, same
-- clamp; teleport_unit documented itself "No obstacle checks", same clamp.
-- None read State.units, State.husks, a terrain region or the base radius, so
-- a 5" knockback travelled 5" through models, husks and tall blocks and could
-- end with two bases fully overlapped.
--
-- WHAT WAS WRONG (B-17). Dimension Breach and Mind Harvest deployed at the
-- walk's point (the walk's clause is the CENTRE +/- 0.5"), Back for More at
-- the defeated enemy's point; none read Movement.base_in_bounds.
--
-- WHAT THIS PINS.
--   A. Movement.forced_move_stop: the first contact along the ray -- the
--      edge (per axis), a unit or husk (ray vs circle of r + r_other), a tall
--      or short region (scan + bisect) -- the nearest wins; the radius
--      matters. A MODEL the base already overlaps at the origin is skipped
--      when moving AWAY from it (dot product) and stops the move at 0 when
--      moving TOWARD it. A REGION the base already clips may not be clipped
--      DEEPER (the centre's distance to the polygon may not shrink -- which
--      also stops a slide into another arm of a concave region); a region
--      the centre starts INSIDE is ignored only until the base clears it.
--   B. force_push / force_pull stop there, say so in chat and report the
--      clipped distance; teleport_unit refuses a point with no room (bounds,
--      models, regions) instead of clamping; clamp_to_bounds is gone.
--   C. The callers: the Knockback door through a real free hit (the prompt is
--      unchanged -- the owner's choice -- the engine clips), Heartstab Blast,
--      the Pull handler, the Teleport skill (AP refunded), Telekinesis (filter
--      + resolver), Amblis Transposition (a swap needs room both ways).
--   D. B-17: Dimension Breach / Mind Harvest refuse an off-board deploy point
--      (filter + resolver); Back for More places at the nearest in-bounds point.
--   F. Source fences so none of it can quietly grow back.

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

before_each(function()
    _tts_mock.snapshot()
    reset_all()
end)

after_each(function()
    Combat._die_override = nil
    Combat._die_override_persist = false
    _tts_mock.restore()
end)

local SOLDIER = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 20 }
local R = 0.75
local MAX = Config.BATTLEFIELD_BOUNDS.max_x -- 15
local MIN = Config.BATTLEFIELD_BOUNDS.min_x -- -15
local TOL = 0.0015 -- the writers back a stop off by 0.001" so "touching" never reads as overlap

---@param id string
---@param owner string
---@param pos table
---@param opts table|nil
local function unit(id, owner, pos, opts)
    opts = opts or {}
    State.add_test_unit({
        unit_id = id,
        card_name = opts.card_name or id,
        owner = owner,
        position = pos,
        guid = opts.guid or ("standee_" .. id),
        max_health = opts.max_health or 20,
        health = opts.health or 20,
        stats = opts.stats or SOLDIER,
        skills = opts.skills or {},
        base_radius = opts.base_radius,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

---Every guid measures `radius`.
local function stub_bridge_radius(radius)
    Bridge.get_base_radius = function()
        return radius
    end
end

---A square terrain piece centred at (cx, cz) with half-width h; `kind` makes
---it an obstacle region (tall / short).
local function register_square_terrain(opts)
    local cx, cz = opts.center[1], opts.center[2]
    local h = opts.half or 1.0
    local poly = { { cx - h, cz - h }, { cx + h, cz - h }, { cx + h, cz + h }, { cx - h, cz + h } }
    local fp = Geometry.make_footprint({ poly }, { cx, cz }, 0)
    local regions = nil
    if opts.kind then
        regions = { { kind = opts.kind, polygon = poly } }
    end
    Terrain.register_terrain({
        guid = opts.guid or "tt",
        card_name = opts.card_name or "Test Terrain",
        position = { cx, 0, cz },
        footprint = fp,
        regions = regions,
        skills = {},
    })
    return State.terrain_pieces[#State.terrain_pieces]
end

local function open_activation(id)
    local res = Actions.begin_activation(id)
    assert.is_true(res and res.valid or false, "fixture: the activation must open: " .. tostring(res and res.reason))
end

local function capture_prints()
    local lines = {}
    _G.printToAll = function(msg)
        table.insert(lines, tostring(msg))
    end
    return lines
end

local function count_lines(lines, needle)
    local n = 0
    for _, l in ipairs(lines) do
        if string.find(l, needle, 1, true) then
            n = n + 1
        end
    end
    return n
end

local function px(id)
    local p = State.units[id].position
    return p.x or p[1]
end

local function pz(id)
    local p = State.units[id].position
    return p.z or p[3]
end

local function give_spell(player_key, card_name, echo)
    local p = State.players[player_key]
    p.hand = p.hand or {}
    table.insert(p.hand, card_name)
    p.echo = echo or 10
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

-- =========================================================================
-- A. The stop computation
-- =========================================================================

describe("S62 CA-17 A: Movement.forced_move_stop", function()
    before_each(function()
        stub_bridge_radius(R)
    end)

    it("A1. nothing in the way: the full distance, no blocker", function()
        unit("u", "player1", { 0, 1, 0 })
        local s = Movement.forced_move_stop("u", 1, 0, 5)
        assert.is_near(5, s.distance_inches, TOL)
        assert.is_near(5, s.stop_pos[1], TOL)
        assert.is_near(0, s.stop_pos[3], TOL)
        assert.is_nil(s.blocker_id)
        assert.is_nil(s.blocker_kind)
    end)

    it("A2. the east edge stops the base at MAX - r (the edge is a tall obstacle)", function()
        unit("u", "player1", { 12, 1, 0 })
        local s = Movement.forced_move_stop("u", 1, 0, 10)
        assert.is_near(MAX - R, s.stop_pos[1], TOL)
        assert.is_near(MAX - R - 12, s.distance_inches, TOL)
        assert.are.equal("edge", s.blocker_kind)
    end)

    it("A3. every side: west, north and south edges stop at the bound -/+ r", function()
        unit("w", "player1", { -13, 1, 0 })
        unit("n", "player1", { 0, 1, 13 })
        unit("s", "player1", { 0, 1, -13 })
        assert.is_near(MIN + R, Movement.forced_move_stop("w", -1, 0, 10).stop_pos[1], TOL)
        assert.is_near(MAX - R, Movement.forced_move_stop("n", 0, 1, 10).stop_pos[3], TOL)
        assert.is_near(MIN + R, Movement.forced_move_stop("s", 0, -1, 10).stop_pos[3], TOL)
    end)

    it("A4. a diagonal push stops at whichever edge the base meets first", function()
        unit("u", "player1", { 13, 1, 10 })
        local s = Movement.forced_move_stop("u", 1, 1, 10)
        -- x reaches MAX - r after (14.25 - 13) * sqrt2 = 1.768"; z would need 4.25 * sqrt2
        assert.is_near(MAX - R, s.stop_pos[1], TOL)
        assert.is_true(s.stop_pos[3] < MAX - R)
        assert.are.equal("edge", s.blocker_kind)
    end)

    it("A5. a unit in the way stops the base at r + r_other (centre to centre)", function()
        unit("u", "player1", { 0, 1, 0 })
        unit("wall", "player2", { 4, 1, 0 })
        local s = Movement.forced_move_stop("u", 1, 0, 6)
        assert.is_near(4 - 2 * R, s.stop_pos[1], TOL)
        assert.are.equal("wall", s.blocker_id)
        assert.are.equal("unit", s.blocker_kind)
        assert.is_false((Movement.position_blocked_by_model(s.stop_pos, R, { u = true })))
    end)

    it("A6. an off-line unit the swept base would clip stops it too; one it would miss does not", function()
        unit("u", "player1", { 0, 1, 0 })
        unit("graze", "player2", { 3, 1, 1.2 }) -- 1.2 < 2r = 1.5 -> the bases would overlap
        local s = Movement.forced_move_stop("u", 1, 0, 6)
        assert.are.equal("graze", s.blocker_id)
        assert.is_true(s.distance_inches < 3)
        State.units["graze"].position = { 3, 1, 1.6 } -- 1.6 > 1.5 -> clear
        local s2 = Movement.forced_move_stop("u", 1, 0, 6)
        assert.is_nil(s2.blocker_id)
        assert.is_near(6, s2.distance_inches, TOL)
    end)

    it('A7. a husk is an obstacle (guid-less husk at the logical 0.4")', function()
        unit("u", "player1", { 0, 1, 0 })
        State.husks["h1"] = { position = { 3, 1, 0 }, active = true }
        local s = Movement.forced_move_stop("u", 1, 0, 6)
        assert.are.equal("h1", s.blocker_id)
        assert.are.equal("husk", s.blocker_kind)
        assert.is_near(3 - R - Placement.HUSK_BASE_RADIUS, s.stop_pos[1], TOL)
    end)

    it("A8. a tall region stops the base where its rim meets the polygon", function()
        unit("u", "player1", { 0, 1, 0 })
        register_square_terrain({ center = { 5, 0 }, half = 1, kind = "tall", card_name = "Block" })
        local s = Movement.forced_move_stop("u", 1, 0, 8)
        -- the block's west face is at x = 4; the base touches it at 4 - r
        assert.is_near(4 - R, s.stop_pos[1], 0.01)
        assert.are.equal("terrain", s.blocker_kind)
        assert.are.equal("Block", s.blocker_id)
    end)

    it("A9. a short region stops it as well (§6.2: taller than the base)", function()
        unit("u", "player1", { 0, 1, 0 })
        register_square_terrain({ center = { 5, 0 }, half = 1, kind = "short", card_name = "Low Wall" })
        local s = Movement.forced_move_stop("u", 1, 0, 8)
        assert.is_near(4 - R, s.stop_pos[1], 0.01)
        assert.are.equal("Low Wall", s.blocker_id)
    end)

    it("A10. the nearest blocker wins across classes", function()
        unit("u", "player1", { 0, 1, 0 })
        unit("far", "player2", { 6, 1, 0 })
        register_square_terrain({ center = { 4, 0 }, half = 0.5, kind = "tall", card_name = "Near Block" })
        local s = Movement.forced_move_stop("u", 1, 0, 10)
        assert.are.equal("Near Block", s.blocker_id)
        assert.is_near(3.5 - R, s.stop_pos[1], 0.01)
    end)

    it("A11. an obstacle the base already overlaps is skipped when moving AWAY from it", function()
        -- a knockback target starts in base contact (or overlap) with its attacker
        unit("u", "player1", { 0.5, 1, 0 })
        unit("attacker", "player2", { 0, 1, 0 })
        local s = Movement.forced_move_stop("u", 1, 0, 3)
        assert.is_near(3, s.distance_inches, TOL)
        assert.is_nil(s.blocker_id)
    end)

    it("A12. ... and stops the move at 0 when moving TOWARD it", function()
        unit("u", "player1", { 0.5, 1, 0 })
        unit("attacker", "player2", { 0, 1, 0 })
        local s = Movement.forced_move_stop("u", -1, 0, 3)
        assert.is_near(0, s.distance_inches, TOL)
        assert.are.equal("attacker", s.blocker_id)
    end)

    it("A13. an origin overhanging the edge: pushed further out stops at 0, pulled back in is free", function()
        unit("u", "player1", { MAX - 0.2, 1, 0 }) -- base 0.55" over the east edge
        local out = Movement.forced_move_stop("u", 1, 0, 3)
        assert.is_near(0, out.distance_inches, TOL)
        assert.are.equal("edge", out.blocker_kind)
        local back = Movement.forced_move_stop("u", -1, 0, 3)
        assert.is_near(3, back.distance_inches, TOL)
        assert.is_nil(back.blocker_id)
    end)

    it(
        "A14. a base already clipping a region may slide along or away from it; pushed INTO it, it stops at once",
        function()
            register_square_terrain({ center = { 5, 0 }, half = 1, kind = "tall", card_name = "Block" })
            unit("u", "player1", { 3.6, 1, 0 }) -- rim at 4.35 > the face at 4: clipping by 0.35"
            local along = Movement.forced_move_stop("u", 0, 1, 3)
            assert.is_near(3, along.distance_inches, TOL)
            local away = Movement.forced_move_stop("u", -1, 0, 3)
            assert.is_near(3, away.distance_inches, TOL)
            local into = Movement.forced_move_stop("u", 1, 0, 3)
            assert.is_near(0, into.distance_inches, TOL)
            assert.are.equal("Block", into.blocker_id)
            -- any direction with a component INTO the face deepens the contact
            -- and is stopped at once too
            local slant = Movement.forced_move_stop("u", 1, 3, 6)
            assert.is_near(0, slant.distance_inches, TOL)
            assert.are.equal("Block", slant.blocker_id)
        end
    )

    it("A15. a zero or NaN direction, or a non-positive distance, moves nothing", function()
        unit("u", "player1", { 0, 1, 0 })
        assert.is_near(0, Movement.forced_move_stop("u", 0, 0, 5).distance_inches, TOL)
        assert.is_near(0, Movement.forced_move_stop("u", 0 / 0, 1, 5).distance_inches, TOL)
        assert.is_near(0, Movement.forced_move_stop("u", 1, 0, 0).distance_inches, TOL)
        assert.is_near(0, Movement.forced_move_stop("u", 1, 0, 0 / 0).distance_inches, TOL)
        local s = Movement.forced_move_stop("u", 0, 0, 5)
        assert.is_near(0, s.stop_pos[1], TOL)
        assert.is_near(0, s.stop_pos[3], TOL)
    end)

    it("A16. the mover's OWN radius decides the stop (a 1.5\" base stops earlier at the edge and at a unit)", function()
        unit("wide", "player1", { 12, 1, 0 }, { base_radius = 1.5 })
        unit("narrow", "player1", { 12, 1, 5 })
        assert.is_near(MAX - 1.5, Movement.forced_move_stop("wide", 1, 0, 10).stop_pos[1], TOL)
        assert.is_near(MAX - R, Movement.forced_move_stop("narrow", 1, 0, 10).stop_pos[1], TOL)
        unit("wall", "player2", { 0, 1, -8 })
        unit("wide2", "player1", { -6, 1, -8 }, { base_radius = 1.5 })
        local s = Movement.forced_move_stop("wide2", 1, 0, 10)
        assert.is_near(-(1.5 + R), s.stop_pos[1], TOL)
    end)

    it("A17. an unknown unit answers a zero move and no blocker", function()
        local s = Movement.forced_move_stop("ghost", 1, 0, 5)
        assert.is_near(0, s.distance_inches, TOL)
        assert.is_nil(s.blocker_id)
    end)

    -- ---- the review round's cover gaps (lens A) ----

    it('A18. the stop is backed off exactly 0.001" so the final base touches and never overlaps', function()
        unit("u", "player1", { 0, 1, 0 })
        unit("wall", "player2", { 4, 1, 0 })
        local s = Movement.forced_move_stop("u", 1, 0, 6)
        assert.is_true(math.abs(s.distance_inches - (2.5 - 0.001)) < 1e-6, "got " .. tostring(s.distance_inches))
        assert.is_true(math.abs(s.stop_pos[1] - 2.499) < 1e-6)
    end)

    it("A19. a terrain stop ends with the rim clear of the face at the exact radius", function()
        unit("u", "player1", { 0, 1, 0 })
        register_square_terrain({ center = { 5, 0 }, half = 1, kind = "tall", card_name = "Block" })
        local s = Movement.forced_move_stop("u", 1, 0, 8)
        assert.is_false((Terrain.circle_overlaps_region(s.stop_pos, R, { tall = true })))
        assert.is_true((Terrain.circle_overlaps_region(s.stop_pos, R + 0.01, { tall = true })))
    end)

    it("A20. a centre that starts INSIDE a region is free to leave it, then meets the next region normally", function()
        register_square_terrain({ guid = "ta", center = { 0, 0 }, half = 1, kind = "tall", card_name = "Block A" })
        register_square_terrain({ guid = "tb", center = { 5, 0 }, half = 1, kind = "tall", card_name = "Block B" })
        unit("u", "player1", { 0.5, 1, 0 }) -- centre inside Block A
        local out = Movement.forced_move_stop("u", -1, 0, 3)
        assert.is_near(3, out.distance_inches, TOL)
        assert.is_nil(out.blocker_id)
        local across = Movement.forced_move_stop("u", 1, 0, 6)
        -- clears A, then the rim meets B's west face at x = 4 - r
        assert.is_near(4 - R, across.stop_pos[1], 0.01)
        assert.are.equal("Block B", across.blocker_id)
    end)

    it("A21. a base clipping one arm of an L cannot slide deeper into its other arm (concave regions)", function()
        local poly = { { 4, -5 }, { 5, -5 }, { 5, 5 }, { -5, 5 }, { -5, 4 }, { 4, 4 } }
        local fp = Geometry.make_footprint({ poly }, { 0, 0 }, 0)
        Terrain.register_terrain({
            guid = "tl",
            card_name = "L Block",
            position = { 0, 0, 0 },
            footprint = fp,
            regions = { { kind = "tall", polygon = poly } },
            skills = {},
        })
        unit("u", "player1", { 3.5, 1, 0 }) -- rim 0.25" into the vertical arm (face x = 4)
        local s = Movement.forced_move_stop("u", -0.2, 1, 6)
        assert.are.equal("L Block", s.blocker_id)
        -- the horizontal arm's face is z = 4: the clip there may not exceed the
        -- 0.25" it started with, so the centre stops at or below 4 - 0.5
        assert.is_true(s.stop_pos[3] <= 3.5 + 0.01, "stopped at z=" .. tostring(s.stop_pos[3]))
        assert.is_true(s.distance_inches > 2.5)
    end)

    it("A22. a husk WITH a standee is measured at its own radius", function()
        Bridge.get_base_radius = function(guid)
            if guid == "husk_big" then
                return 1.5
            end
            return R
        end
        unit("u", "player1", { 0, 1, 0 })
        State.husks["h1"] = { guid = "husk_big", position = { 5, 1, 0 }, active = true }
        local s = Movement.forced_move_stop("u", 1, 0, 8)
        assert.are.equal("h1", s.blocker_id)
        assert.is_near(5 - 1.5 - R, s.stop_pos[1], TOL)
    end)

    it("A23. opts.exclude skips a model and opts.radius overrides the mover's radius (the bot-facing knobs)", function()
        unit("u", "player1", { 0, 1, 0 })
        unit("wall", "player2", { 4, 1, 0 })
        local free = Movement.forced_move_stop("u", 1, 0, 6, { exclude = { wall = true } })
        assert.is_near(6, free.distance_inches, TOL)
        local wide = Movement.forced_move_stop("u", 1, 0, 6, { radius = 1.5 })
        assert.is_near(4 - 1.5 - R, wide.stop_pos[1], TOL)
    end)

    it("A24. a shallow slant into a clipped face is still a contact (the clip must not deepen)", function()
        register_square_terrain({ center = { 5, 0 }, half = 1, kind = "tall", card_name = "Block" })
        unit("u", "player1", { 3.6, 1, 0 })
        local s = Movement.forced_move_stop("u", 0.05, 1, 3)
        assert.is_true(s.distance_inches < 0.01, "got " .. tostring(s.distance_inches))
        assert.are.equal("Block", s.blocker_id)
    end)

    it("A25. a unit whose position is NaN moves nowhere and names NO blocker", function()
        unit("u", "player1", { 0 / 0, 1, 0 })
        local s = Movement.forced_move_stop("u", 1, 0, 3)
        assert.is_near(0, s.distance_inches, TOL)
        assert.is_nil(s.blocker_kind)
    end)

    -- ---- the verifier round's cover gaps ----

    it('Av1. a BLOCKER\'s own radius decides the contact (a 1.5" wall stops a 0.75" mover at 4 - 2.25)', function()
        unit("u", "player1", { 0, 1, 0 })
        unit("wall", "player2", { 4, 1, 0 }, { base_radius = 1.5 })
        local s = Movement.forced_move_stop("u", 1, 0, 6)
        assert.are.equal("wall", s.blocker_id)
        assert.is_near(4 - 1.5 - R, s.stop_pos[1], TOL)
    end)

    it("Av2. a NEGATIVE distance moves nothing (not backwards)", function()
        unit("u", "player1", { 2, 1, 2 })
        local s = Movement.forced_move_stop("u", 1, 0, -3)
        assert.is_near(0, s.distance_inches, TOL)
        assert.is_near(2, s.stop_pos[1], TOL)
        assert.is_nil(s.blocker_kind)
    end)

    it(
        "Av3. a centre starting in one arm of a U cannot be pushed across into the other arm of the SAME region",
        function()
            -- arms x in [-3,-1] and [1,3] for z in [-1,3], joined by a base z in [-3,-1]
            local poly = { { -3, -3 }, { 3, -3 }, { 3, 3 }, { 1, 3 }, { 1, -1 }, { -1, -1 }, { -1, 3 }, { -3, 3 } }
            local fp = Geometry.make_footprint({ poly }, { 0, 0 }, 0)
            Terrain.register_terrain({
                guid = "tu",
                card_name = "U Block",
                position = { 0, 0, 0 },
                footprint = fp,
                regions = { { kind = "tall", polygon = poly } },
                skills = {},
            })
            unit("u", "player1", { -2, 1, 1 }) -- centre inside the left arm
            local s = Movement.forced_move_stop("u", 1, 0, 6)
            -- clears the left arm at x = -1 + r, meets the right arm's face x = 1 at 1 - r
            assert.are.equal("U Block", s.blocker_id)
            assert.is_near(1 - R, s.stop_pos[1], 0.01)
        end
    )
end)

-- =========================================================================
-- B. The writers
-- =========================================================================

describe("S62 CA-17 B: force_push / force_pull / teleport_unit", function()
    before_each(function()
        stub_bridge_radius(R)
    end)

    it("B1. force_push stops at a unit, reports the clipped distance and the blocker, and says so", function()
        local lines = capture_prints()
        unit("u", "player1", { 0, 1, 0 }, { card_name = "Raider" })
        unit("wall", "player2", { 4, 1, 0 }, { card_name = "Knight" })
        local res = Movement.force_push("u", { -1, 1, 0 }, 5)
        assert.is_true(res.moved)
        assert.is_near(4 - 2 * R, res.new_position[1], TOL)
        assert.is_near(4 - 2 * R, px("u"), TOL)
        assert.is_near(2.5, res.moved_inches, TOL)
        assert.are.equal(5, res.requested_inches)
        assert.are.equal("wall", res.stopped_by)
        assert.are.equal("unit", res.stopped_kind)
        assert.are.equal(1, count_lines(lines, 'Raider pushed 2.5" of 5"'))
        assert.are.equal(1, count_lines(lines, "stopped by Knight"))
    end)

    it("B2. force_push that cannot move at all: moved = false, no event, one blocked line", function()
        local lines = capture_prints()
        unit("u", "player1", { 0, 1, 0 }, { card_name = "Raider" })
        unit("wall", "player2", { 1.5, 1, 0 }, { card_name = "Knight" }) -- base-touching
        local fired = 0
        Events.on("on_move_resolved", function()
            fired = fired + 1
        end, { source_id = "s62_b2" })
        local res = Movement.force_push("u", { -1, 1, 0 }, 3)
        Events.off("s62_b2")
        assert.is_false(res.moved)
        assert.are.equal("wall", res.stopped_by)
        assert.is_near(0, px("u"), TOL)
        assert.are.equal(0, fired)
        assert.are.equal(1, count_lines(lines, "Raider cannot be pushed"))
        assert.are.equal(1, count_lines(lines, "blocked by Knight"))
    end)

    it("B3. force_push into the edge leaves the base ON the mat (no centre clamp) and names the edge", function()
        local lines = capture_prints()
        unit("u", "player1", { 13, 1, 0 })
        local res = Movement.force_push("u", { 0, 1, 0 }, 10)
        assert.is_true(res.moved)
        assert.is_near(MAX - R, res.new_position[1], TOL)
        assert.is_true((Movement.base_in_bounds(State.units["u"].position, R)))
        assert.are.equal("edge", res.stopped_kind)
        assert.are.equal(1, count_lines(lines, "stopped by the battlefield edge"))
    end)

    it("B4. a free push prints nothing extra and reports moved_inches = requested", function()
        local lines = capture_prints()
        unit("u", "player1", { 0, 1, 0 })
        local res = Movement.force_push("u", { -3, 1, 0 }, 5)
        assert.is_true(res.moved)
        assert.is_near(5, res.moved_inches, TOL)
        assert.is_nil(res.stopped_by)
        assert.are.equal(0, count_lines(lines, "pushed"))
        assert.are.equal(0, count_lines(lines, "stopped"))
    end)

    it("B5. the on_move_resolved payload carries the stop (destination = the stop point, stopped_by)", function()
        unit("u", "player1", { 0, 1, 0 })
        unit("wall", "player2", { 4, 1, 0 })
        local payload
        Events.on("on_move_resolved", function(p)
            payload = p
        end, { source_id = "s62_b5" })
        Movement.force_push("u", { -1, 1, 0 }, 5)
        Events.off("s62_b5")
        assert.is_not_nil(payload)
        assert.is_true(payload.forced)
        assert.are.equal("push", payload.force_type)
        assert.is_near(4 - 2 * R, payload.destination[1], TOL)
        assert.are.equal("wall", payload.stopped_by)
        assert.are.equal("unit", payload.stopped_kind)
    end)

    it("B5b. a push from the mover's own point goes +x (the arbitrary-direction fallback)", function()
        unit("u", "player1", { 2, 1, 2 })
        local res = Movement.force_push("u", { 2, 1, 2 }, 3)
        assert.is_true(res.moved)
        assert.is_near(5, px("u"), TOL)
        assert.is_near(2, pz("u"), TOL)
    end)

    it("B6. force_pull stops at base contact with a bystander between the two", function()
        local lines = capture_prints()
        unit("u", "player1", { 8, 1, 0 }, { card_name = "Archer" })
        unit("between", "player2", { 4, 1, 0 }, { card_name = "Husk Bearer" })
        local res = Movement.force_pull("u", { 0, 1, 0 }, 6)
        assert.is_true(res.moved)
        assert.is_near(4 + 2 * R, px("u"), TOL)
        assert.are.equal("between", res.stopped_by)
        assert.are.equal(1, count_lines(lines, 'Archer pulled 2.5" of 6"'))
    end)

    it("B7. force_pull: the standoff still governs when it is the nearer cap", function()
        unit("u", "player1", { 5, 1, 0 })
        unit("bearer", "player2", { 0, 1, 0 })
        local standoff = 2 * R + 0.25
        local res = Movement.force_pull("u", State.units["bearer"].position, 10, standoff)
        assert.is_true(res.moved)
        assert.is_near(standoff, px("u"), TOL)
        assert.is_nil(res.stopped_by) -- the standoff is not an obstacle
    end)

    it("B8. force_pull without a standoff still cannot end on the bearer: base contact", function()
        unit("u", "player1", { 5, 1, 0 })
        unit("bearer", "player2", { 0, 1, 0 })
        local res = Movement.force_pull("u", State.units["bearer"].position, 10)
        assert.is_true(res.moved)
        assert.is_near(2 * R, px("u"), TOL)
        assert.are.equal("bearer", res.stopped_by)
    end)

    it("B8b. the pull's chat line names the REQUESTED distance even when the standoff capped it first", function()
        local lines = capture_prints()
        unit("u", "player1", { 8, 1, 0 }, { card_name = "Archer" })
        unit("bearer", "player2", { 0, 1, 0 })
        unit("between", "player2", { 4, 1, 0 }, { card_name = "Wall" })
        local res = Movement.force_pull("u", State.units["bearer"].position, 10, 1.75) -- cap 6.25 < 10
        assert.are.equal("between", res.stopped_by)
        assert.are.equal(10, res.requested_inches)
        assert.are.equal(1, count_lines(lines, 'Archer pulled 2.5" of 10"'))
    end)

    it("B9. a diagonal pull whose base would clip a tall block stops at the block", function()
        unit("u", "player1", { 8, 1, 8 })
        register_square_terrain({ center = { 4, 4 }, half = 1, kind = "tall", card_name = "Block" })
        local res = Movement.force_pull("u", { 0, 1, 0 }, 11)
        assert.is_true(res.moved)
        assert.are.equal("Block", res.stopped_by)
        assert.is_false((Terrain.circle_overlaps_region(State.units["u"].position, R - 0.01, { tall = true })))
        assert.is_true(px("u") > 5)
    end)

    it("B10. teleport_unit refuses a base off the battlefield instead of clamping", function()
        unit("u", "player1", { 0, 1, 0 })
        local res = Movement.teleport_unit("u", { 50, 1, 50 })
        assert.is_false(res.moved)
        assert.are.equal("destination off the battlefield", res.reason)
        assert.is_near(0, px("u"), TOL)
        local edge = Movement.teleport_unit("u", { MAX - 0.5, 1, 0 }) -- base 0.25" over
        assert.is_false(edge.moved)
    end)

    it("B11. teleport_unit refuses a point on a model or a husk", function()
        unit("u", "player1", { 0, 1, 0 })
        unit("other", "player2", { 6, 1, 0 })
        State.husks["h1"] = { position = { -6, 1, 0 }, active = true }
        local on_unit = Movement.teleport_unit("u", { 6.5, 1, 0 })
        assert.is_false(on_unit.moved)
        assert.are.equal("destination overlaps other", on_unit.reason)
        local on_husk = Movement.teleport_unit("u", { -6, 1, 0.5 })
        assert.is_false(on_husk.moved)
        assert.are.equal("destination overlaps h1", on_husk.reason)
        assert.is_near(0, px("u"), TOL)
    end)

    it("B12. teleport_unit refuses a base inside a tall or short region, names the card", function()
        unit("u", "player1", { 0, 1, 0 })
        register_square_terrain({ center = { 6, 0 }, half = 1, kind = "short", card_name = "Low Wall" })
        local res = Movement.teleport_unit("u", { 4.6, 1, 0 }) -- rim 5.35 > the face at 5
        assert.is_false(res.moved)
        assert.are.equal("destination overlaps obstacle Low Wall", res.reason)
    end)

    it("B13. teleport_unit still places a legal point exactly, far away, and fires the event", function()
        unit("u", "player1", { 0, 1, 0 })
        local payload
        Events.on("on_move_resolved", function(p)
            payload = p
        end, { source_id = "s62_b13" })
        local res = Movement.teleport_unit("u", { 10, 1, -12 })
        Events.off("s62_b13")
        assert.is_true(res.moved)
        assert.is_near(10, px("u"), TOL)
        assert.is_near(-12, pz("u"), TOL)
        assert.are.equal("teleport", payload.force_type)
    end)

    it("B14. teleport_unit refuses a non-position with the reason 'not a position'", function()
        unit("u", "player1", { 0, 1, 0 })
        for _, bad in ipairs({ {}, { 0 / 0, 1, 0 }, "here" }) do
            local res = Movement.teleport_unit("u", bad)
            assert.is_false(res.moved)
            assert.are.equal("not a position", res.reason)
        end
    end)

    it("B14b. a SHORT teleport is legal: the mover's own base at the origin is not an obstacle to its place", function()
        unit("u", "player1", { 0, 1, 0 })
        local res = Movement.teleport_unit("u", { 1, 1, 0 })
        assert.is_true(res.moved, tostring(res.reason))
        assert.is_near(1, px("u"), TOL)
    end)

    it("B14c. a stop a hair short of the request prints no 'stopped by' line (the 0.05\" threshold)", function()
        local lines = capture_prints()
        unit("u", "player1", { 0, 1, 0 })
        unit("wall", "player2", { 3.4995, 1, 0 }) -- contact at 1.9995, request 2
        local res = Movement.force_push("u", { -1, 1, 0 }, 2)
        assert.is_true(res.moved)
        assert.are.equal("wall", res.stopped_by)
        assert.is_true(res.moved_inches < 2 and res.moved_inches > 1.99)
        assert.are.equal(0, count_lines(lines, "stopped by"))
    end)

    it("B15. Movement.place_point_ok is the shared read (ok, reason) the writers and filters use", function()
        unit("u", "player1", { 0, 1, 0 })
        unit("other", "player2", { 6, 1, 0 })
        assert.is_true((Movement.place_point_ok("u", { 3, 1, 3 })))
        local ok, why = Movement.place_point_ok("u", { 6, 1, 0.3 })
        assert.is_false(ok)
        assert.are.equal("destination overlaps other", why)
        local ok2, why2 = Movement.place_point_ok("u", { MAX, 1, 0 })
        assert.is_false(ok2)
        assert.are.equal("destination off the battlefield", why2)
    end)

    it(
        "B16. Movement.nearest_in_bounds pulls a centre into [MIN + r, MAX - r] and leaves an inside point alone",
        function()
            local p = Movement.nearest_in_bounds({ 20, 1, -20 }, R)
            assert.is_near(MAX - R, p[1], TOL)
            assert.is_near(MIN + R, p[3], TOL)
            assert.are.equal(1, p[2])
            local q = Movement.nearest_in_bounds({ x = 5, y = 1, z = -3 }, R)
            assert.are.equal(5, q[1])
            assert.are.equal(-3, q[3])
        end
    )
end)

-- =========================================================================
-- C. The callers
-- =========================================================================

describe("S62 CA-17 C: the forced-move emitters", function()
    before_each(function()
        stub_bridge_radius(R)
    end)

    ---Answer every knockback prompt with `n`; everything else falls through.
    local function answer_knockback(n, log)
        State._decision_auto_resolver = function(d)
            if log then
                table.insert(log, d)
            end
            if d.type == "knockback_decision" then
                return n
            end
            return nil
        end
    end

    it(
        "C1. Knockback through a real free hit: the defender stops base-to-base with a bystander; prompt max kept",
        function()
            local lines = capture_prints()
            local prompts = {}
            answer_knockback(4, prompts)
            unit("ret", "player2", { 0, 1, 0 }, {
                card_name = "Soldier",
                stats = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 12, hp = 10 },
            })
            unit("target", "player1", { 1.5, 1, 0 }, {
                card_name = "Runner",
                stats = { acc = 0, pow = "3/1", rng = 0, spd = 4, def = 10, hp = 20 },
            })
            unit("bystander", "player1", { 4.5, 1, 0 }, { card_name = "Knight" })
            EffectRegistry.equip_attachment("ret", "Horned Helmet") -- Knockback 4
            Combat._die_override = 15
            Combat.resolve_retaliation("ret", "target", function() end, "free_hit")

            local kb = {}
            for _, d in ipairs(prompts) do
                if d.type == "knockback_decision" then
                    table.insert(kb, d)
                end
            end
            assert.are.equal(1, #kb)
            assert.are.equal(4, kb[1].context.max_inches)
            -- 1.5 -> would reach 5.5; the Knight at 4.5 stops it at 4.5 - 1.5 = 3.0
            assert.is_near(4.5 - 2 * R, px("target"), TOL)
            assert.is_near(4.5, px("bystander"), TOL)
            assert.are.equal(1, count_lines(lines, 'Runner pushed 1.5" of 4"'))
            assert.are.equal(1, count_lines(lines, "stopped by Knight"))
            assert.is_true(State.units["target"].health < 20, "the hit still lands after the push")
        end
    )

    it("C2. Knockback whose push is blocked at 0: the line, the defender stays, the attack completes", function()
        local lines = capture_prints()
        answer_knockback(4)
        unit("ret", "player2", { 0, 1, 0 }, {
            card_name = "Soldier",
            stats = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 12, hp = 10 },
        })
        unit("target", "player1", { 1.5, 1, 0 }, {
            card_name = "Runner",
            stats = { acc = 0, pow = "3/1", rng = 0, spd = 4, def = 10, hp = 20 },
        })
        unit("bystander", "player1", { 3, 1, 0 }, { card_name = "Knight" }) -- base-touching behind
        EffectRegistry.equip_attachment("ret", "Horned Helmet")
        Combat._die_override = 15
        local done = false
        Combat.resolve_retaliation("ret", "target", function()
            done = true
        end, "free_hit")
        assert.is_true(done, "the retaliation chain must complete")
        assert.is_near(1.5, px("target"), TOL)
        assert.are.equal(1, count_lines(lines, "Runner cannot be pushed"))
        assert.is_true(State.units["target"].health < 20)
    end)

    it("C3. the knockback panel is NOT shrunk by an obstacle (owner's choice: the engine clips)", function()
        unit("atk", "player1", { 0, 1, 0 })
        unit("def", "player2", { 1.5, 1, 0 })
        unit("bystander", "player1", { 3, 1, 0 })
        local active = {}
        local orig = UI.setAttribute
        _G.UI.setAttribute = function(id, attr, value)
            if attr == "active" then
                active[id] = value
            end
        end
        UI_Decision._show_knockback_decision({
            context = { attacker_id = "atk", target_id = "def", max_inches = 5 },
        })
        _G.UI.setAttribute = orig
        for i = 1, 5 do
            assert.are.equal("true", active["engineKnockbackBtn" .. i], "button " .. i)
        end
    end)

    it("C4. Heartstab Blast's 2\" push stops on a bystander behind the victim", function()
        local caster = unit("caster", "player1", { -5, 1, -5 })
        unit("ally_center", "player1", { 5, 1, 0 })
        unit("victim", "player2", { 5.5, 1, 0 })
        -- 8.0: rim 1.5" from the ally, so NOT "nearby" (no damage, no push of
        -- its own); the victim's 2" push would carry it to 7.5, through it
        unit("behind", "player2", { 8.0, 1, 0 })
        open_activation(caster)
        give_spell("player1", "Heartstab Blast", 10)
        local res = Spells.play_spell("player1", "Heartstab Blast", { "ally_center" })
        assert.is_true(res == true or (type(res) == "table" and res.valid ~= false), "fixture: the cast must go")
        assert.is_near(8.0 - 2 * R, px("victim"), TOL)
        assert.is_near(8.0, px("behind"), TOL)
        assert.are.equal(20, State.units["behind"].health)
    end)

    it("C5. the Pull handler stops the pulled enemy on a bystander between it and the bearer", function()
        State._decision_auto_resolver = function(d)
            if d.type == "pull_decision" then
                return 6
            end
            return nil
        end
        unit("bearer", "player1", { 0, 1, 0 }, { skills = { { name = "Pull", level = 6 } } })
        unit("enemy", "player2", { 8, 1, 0 })
        unit("between", "player1", { 4, 1, 0 })
        local ev = {
            attacker_id = "bearer",
            target_id = "enemy",
            attack_type = "ranged",
            result = { result_type = "hit", damage = 1, is_critical = false },
            defeated = false,
            retaliators = {},
            continuations = {},
        }
        Events.fire("on_attack_resolved", ev)
        for _, cont in ipairs(ev.continuations) do
            cont(function() end)
        end
        assert.is_near(4 + 2 * R, px("enemy"), TOL)
    end)

    it("C6. the Teleport skill refuses an off-board point through the resolver and refunds the 2 AP", function()
        local lines = capture_prints()
        local uid = unit("tp", "player1", { 0, 1, 0 }, { skills = { { name = "Teleport", level = 1 } } })
        open_activation(uid)
        local result
        APSkills.use_skill(uid, "Teleport", { { MAX, 1, 0 } }, function(r)
            result = r
        end)
        assert.is_false(result.valid)
        assert.are.equal("destination off the battlefield", result.reason)
        assert.are.equal(2, Actions.get_current_ap())
        assert.is_near(0, px(uid), TOL)
        assert.are.equal(0, count_lines(lines, "pushed"))
    end)

    it("C7. the Teleport skill refuses a point inside a tall block too, and still works on a clear point", function()
        local uid = unit("tp", "player1", { 0, 1, 0 }, { skills = { { name = "Teleport", level = 1 } } })
        register_square_terrain({ center = { 6, 0 }, half = 1, kind = "tall", card_name = "Block" })
        open_activation(uid)
        local result
        APSkills.use_skill(uid, "Teleport", { { 6, 1, 0 } }, function(r)
            result = r
        end)
        assert.is_false(result.valid)
        assert.are.equal("destination overlaps obstacle Block", result.reason)
        assert.are.equal(2, Actions.get_current_ap())
        APSkills.use_skill(uid, "Teleport", { { 10, 1, 5 } }, function(r)
            result = r
        end)
        assert.is_true(result.valid)
        assert.is_near(10, px(uid), TOL)
    end)

    it("C8. Telekinesis' position filter refuses the three shapes and accepts a clear point", function()
        unit("caster", "player1", { -5, 1, -5 })
        unit("target", "player2", { 5, 1, 0 })
        unit("other", "player2", { 8, 1, 0 })
        register_square_terrain({ center = { 5, -4 }, half = 1, kind = "tall", card_name = "Block" })
        local slot = Spells.DEFINITIONS["Telekinesis"].target_slots[2]
        local ok, why = slot.position_filter({ 8, 1, 0.5 }, { "target" })
        assert.is_false(ok)
        assert.truthy(why:find("overlap", 1, true), why)
        local ok2, why2 = slot.position_filter({ 5, 1, -3.5 }, { "target" })
        assert.is_false(ok2)
        assert.truthy(why2:find("Block", 1, true), why2)
        -- within 5" but the base would hang over the north edge: move the target first
        State.units["target"].position = { 0, 1, 12 }
        local ok3, why3 = slot.position_filter({ 0, 1, MAX - 0.5 }, { "target" })
        assert.is_false(ok3)
        assert.truthy(why3:find("battlefield", 1, true), why3)
        assert.is_true((slot.position_filter({ 0, 1, 10 }, { "target" })))
    end)

    it(
        "C9. Telekinesis' resolver mirrors the filter: a scripted off-board point leaves the unit and says why",
        function()
            local lines = capture_prints()
            local caster = unit("caster", "player1", { -5, 1, -5 })
            unit("target", "player2", { 0, 1, 12 })
            open_activation(caster)
            give_spell("player1", "Telekinesis", 10)
            Spells.play_spell("player1", "Telekinesis", { "target", { 0, 1, MAX - 0.5 } })
            assert.is_near(12, pz("target"), TOL)
            -- S193 (online fix 6.6): the refusal plus the public "<Seat> casts Telekinesis." line
            assert.are.equal(2, count_lines(lines, "Telekinesis"))
            assert.are.equal(1, count_lines(lines, "off the battlefield"))
        end
    )

    it(
        -- S289 (December 2026 FAQ p18, owner): was "refused"; the base that does not fit lands at the nearest point
        -- where it does (Movement.swap_points).
        "C10. Amblis Transposition: a base that would not fit at the other's spot lands at the nearest fitting point",
        function()
            local lines = capture_prints()
            local caster = unit("caster", "player1", { -5, 1, -5 })
            unit("wide", "player1", { 6, 1, 0 }, { base_radius = 1.5 }) -- rim 6.15" from "narrow": within 10
            unit("narrow", "player2", { MAX - 0.8, 1, 0 }) -- legal for its 0.75 base (rim 14.95), not for 1.5
            local slot = Spells.DEFINITIONS["Amblis Transposition"].target_slots[2]
            assert.is_true((slot.candidate_filter("narrow", { "wide" })))
            open_activation(caster)
            give_spell("player1", "Amblis Transposition", 10)
            Spells.play_spell("player1", "Amblis Transposition", { "wide", "narrow" })
            assert.is_near(MAX - 1.5, px("wide"), 0.06)
            assert.is_near(6, px("narrow"), TOL)
            assert.are.equal(1, count_lines(lines, "placed at the nearest point its base fits"))
        end
    )

    it(
        "C12. the Teleport DOOR refuses a drop inside a block before the free hits, snaps the standee home and re-asks",
        function()
            -- review lens B (BLOCKER): use_skill resolves the provoked free hits
            -- BEFORE the resolver, so a refusal from teleport_unit alone landed
            -- after the engaged caster had been hit -- and on every retry.
            local lines = capture_prints()
            local uid = unit("tp", "player1", { 0, 1, 0 }, { skills = { { name = "Teleport", level = 1 } } })
            unit(
                "foe",
                "player2",
                { 1.6, 1, 0 },
                { stats = { acc = 10, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 20 } }
            )
            register_square_terrain({ center = { 6, 0 }, half = 1, kind = "tall", card_name = "Block" })
            Engagement.update()
            assert.is_true(Engagement.is_engaged("tp"), "fixture: the caster must be engaged")
            open_activation(uid)
            local snaps = 0
            local orig_snap = Phases._snap_standee_to
            Phases._snap_standee_to = function(...)
                snaps = snaps + 1
                return orig_snap(...)
            end
            Phases._prompt_skill_position(uid, "Teleport", APSkills.DEFINITIONS["Teleport"])
            assert.are.equal("action_select_skill_position", State.pending_decision and State.pending_decision.type)
            State.resolve_decision({ destination = { 6, 1, 0 } })
            Phases._snap_standee_to = orig_snap
            assert.are.equal(20, State.units["tp"].health, "no free hit was resolved")
            assert.are.equal(2, Actions.get_current_ap())
            assert.is_near(0, px("tp"), TOL)
            assert.are.equal(
                "action_select_skill_position",
                State.pending_decision and State.pending_decision.type,
                "re-asked"
            )
            assert.are.equal(1, count_lines(lines, "Teleport: destination overlaps obstacle Block"))
            assert.is_true(snaps >= 1, "the standee was snapped home")
            -- the same door accepts a clear point and the skill resolves
            State.resolve_decision({ destination = { 10, 1, 5 } })
            assert.is_near(10, px("tp"), TOL)
        end
    )

    it(
        'C12b. the Teleport DOOR pulls a drop up to 0.5" over the edge onto the battlefield (G29) and resolves',
        function()
            local lines = capture_prints()
            local uid = unit("tp", "player1", { 0, 1, 0 }, { skills = { { name = "Teleport", level = 1 } } })
            open_activation(uid)
            Phases._prompt_skill_position(uid, "Teleport", APSkills.DEFINITIONS["Teleport"])
            State.resolve_decision({ destination = { MAX - 0.5, 1, 3 } }) -- base 0.25" over
            assert.is_near(MAX - R, px("tp"), TOL)
            assert.is_near(3, pz("tp"), TOL)
            assert.are.equal(0, Actions.get_current_ap())
            assert.are.equal(1, count_lines(lines, "Teleport pulled onto the battlefield"))
        end
    )

    -- S289 (December 2026 FAQ p18, owner: Swap Spellbound as Amblis Transposition): was "refused, AP refunded".
    it("C13. Swap Spellbound: no room at the ally's spot -- the nearest fitting point; a fitting pair swaps", function()
        -- verifier round: the unfit ally must be WITHIN the skill's 10" so the
        -- fit clause, not the range gate, is what refuses it
        local uid = unit("nariev", "player1", { 12, 1, 0 }, {
            base_radius = 1.5,
            skills = { { name = "Swap Spellbound", level = 1 } },
        })
        unit("sb_edge", "player1", { MAX - 0.8, 1, 3 }, { card_name = "Arcane Sentinel" }) -- rim 1.47" away
        unit("sb_far", "player1", { 8, 1, 0 }, { card_name = "Arcane Sentinel" }) -- rim 1.75" away
        open_activation(uid)
        assert.is_true((Movement.is_within(uid, "sb_edge", 10)), "fixture: within the skill's range")
        assert.is_true((APSkills.is_valid_target(uid, "Swap Spellbound", "sb_edge")), "offered: a point fits nearby")
        assert.is_true((APSkills.is_valid_target(uid, "Swap Spellbound", "sb_far")))
        local result
        APSkills.use_skill(uid, "Swap Spellbound", { "sb_edge" }, function(r)
            result = r
        end)
        assert.is_true(result.valid, tostring(result.reason))
        assert.is_near(MAX - 1.5, px("nariev"), 0.06)
        assert.is_near(12, px("sb_edge"), TOL)
        assert.is_true((Movement.place_point_ok(uid, State.units[uid].position)))
        APSkills.use_skill(uid, "Swap Spellbound", { "sb_far" }, function(r)
            result = r
        end)
        assert.is_true(result.valid, tostring(result.reason))
        assert.is_near(8, px("nariev"), TOL)
    end)

    it(
        -- S289: was "refused too"; the wide one lands at the nearest fitting point whichever is named first.
        "C13b. the swap is judged BOTH ways: the narrow unit named first, the wide one second, lands the same",
        function()
            local caster = unit("caster", "player1", { -5, 1, -5 })
            unit("wide", "player1", { 6, 1, 0 }, { base_radius = 1.5 })
            unit("narrow", "player2", { MAX - 0.8, 1, 0 })
            local slot = Spells.DEFINITIONS["Amblis Transposition"].target_slots[2]
            assert.is_true((slot.candidate_filter("wide", { "narrow" })))
            open_activation(caster)
            give_spell("player1", "Amblis Transposition", 10)
            Spells.play_spell("player1", "Amblis Transposition", { "narrow", "wide" })
            assert.is_near(MAX - 1.5, px("wide"), 0.06)
            assert.is_near(6, px("narrow"), TOL)
        end
    )

    it("C14. Heartstab Blast pushes the farthest victim first, so two victims in line both slide clear", function()
        local caster = unit("caster", "player1", { -5, 1, -5 })
        unit("ally_center", "player1", { 5, 1, 0 })
        unit("v_near", "player2", { 5.5, 1, 0 })
        unit("v_far", "player2", { 7.0, 1, 0 }) -- touching v_near; rim 0.5" from the ally: nearby
        open_activation(caster)
        give_spell("player1", "Heartstab Blast", 10)
        Spells.play_spell("player1", "Heartstab Blast", { "ally_center" })
        assert.is_near(9.0, px("v_far"), TOL)
        assert.is_near(7.5, px("v_near"), TOL)
    end)

    it("C11. Amblis Transposition still swaps a pair that fits both ways", function()
        local caster = unit("caster", "player1", { -5, 1, -5 })
        unit("a", "player1", { 0, 1, 0 })
        unit("b", "player2", { 8, 1, 0 })
        local slot = Spells.DEFINITIONS["Amblis Transposition"].target_slots[2]
        assert.is_true((slot.candidate_filter("b", { "a" })))
        open_activation(caster)
        give_spell("player1", "Amblis Transposition", 10)
        Spells.play_spell("player1", "Amblis Transposition", { "a", "b" })
        assert.is_near(8, px("a"), TOL)
        assert.is_near(0, px("b"), TOL)
    end)
end)

-- =========================================================================
-- D. B-17 -- the three scripted deploy points
-- =========================================================================

describe("S62 B-17 D: Dimension Breach / Mind Harvest / Back for More read the bounds", function()
    before_each(function()
        stub_bridge_radius(R)
    end)

    it("D1. Dimension Breach's position slot refuses a point whose base hangs over the edge", function()
        local slot = Spells.DEFINITIONS["Dimension Breach"].target_slots[2]
        assert.is_function(slot.position_filter)
        local ok, why = slot.position_filter({ MAX - 0.5, 1, 0 }, { "Raider" }, {}, "player1")
        assert.is_false(ok)
        assert.truthy(why:find("battlefield", 1, true), why)
        assert.is_true((slot.position_filter({ 0, 1, 0 }, { "Raider" }, {}, "player1")))
    end)

    it("D2. Mind Harvest's position slot refuses the same point", function()
        local slot = Spells.DEFINITIONS["Mind Harvest"].target_slots[2]
        assert.is_function(slot.position_filter)
        local ok, why = slot.position_filter({ 0, 1, MIN + 0.5 }, { "Raider" }, {}, "player2")
        assert.is_false(ok)
        assert.truthy(why:find("battlefield", 1, true), why)
        -- S321 (owner ruling 2026-12-26): the accepted point must also be a normal deploy point of the deploying
        -- seat (player1 here): one inside its zone.
        State.round = 1
        State.deployment_zone = { player1 = 4, player2 = 1 }
        assert.is_true((slot.position_filter({ -12, 1, -12 }, { "Raider" }, {}, "player2")))
    end)

    it(
        "D3. the Dimension Breach resolver refuses a scripted off-board point: nothing deployed, the card stays",
        function()
            local lines = capture_prints()
            local caster = unit("caster", "player1", { -5, 1, -5 })
            open_activation(caster)
            give_spell("player1", "Dimension Breach", 30)
            local p = State.players.player1
            table.insert(p.hand, "Citadel Crossbowman") -- a real unit card (echo 3); D3b is the control
            local before = 0
            for _ in pairs(State.units) do
                before = before + 1
            end
            local echo_after_spell = 30 - (Spells.DEFINITIONS["Dimension Breach"].echo_cost or 0)
            Spells.play_spell("player1", "Dimension Breach", { "Citadel Crossbowman", { MAX - 0.5, 1, 0 } })
            local after = 0
            for _ in pairs(State.units) do
                after = after + 1
            end
            assert.are.equal(before, after)
            local still_in_hand = false
            for _, c in ipairs(p.hand) do
                if c == "Citadel Crossbowman" then
                    still_in_hand = true
                end
            end
            assert.is_true(still_in_hand)
            assert.are.equal(echo_after_spell, p.echo, "the unit's echo was not charged")
            assert.are.equal(1, count_lines(lines, "not fully on the battlefield"))
        end
    )

    it("D3b. the same cast at a legal point deploys the unit (control for D3)", function()
        local caster = unit("caster", "player1", { -5, 1, -5 })
        open_activation(caster)
        give_spell("player1", "Dimension Breach", 30)
        table.insert(State.players.player1.hand, "Citadel Crossbowman")
        Spells.play_spell("player1", "Dimension Breach", { "Citadel Crossbowman", { 5, 1, 5 } })
        local found = nil
        for uid, u in pairs(State.units) do
            if u.card_name == "Citadel Crossbowman" then
                found = uid
            end
        end
        assert.is_not_nil(found, "the unit deploys at a legal point")
        assert.is_near(5, px(found), TOL)
    end)

    it(
        "D5. the Mind Harvest resolver refuses a scripted off-board point: nothing stolen, the opponent keeps the card",
        function()
            local lines = capture_prints()
            local caster = unit("caster", "player1", { -5, 1, -5 })
            open_activation(caster)
            give_spell("player1", "Mind Harvest", 30)
            State.players.player2.hand = { "Citadel Crossbowman" }
            Spells.play_spell("player1", "Mind Harvest", { "Citadel Crossbowman", { 0, 1, MIN + 0.5 } })
            assert.are.equal(1, #State.players.player2.hand)
            for _, u in pairs(State.units) do
                assert.is_not.equal("Citadel Crossbowman", u.card_name)
            end
            assert.are.equal(1, count_lines(lines, "Mind Harvest: that point is not fully on the battlefield"))
        end
    )

    it(
        "D4. Back for More deploys at the nearest in-bounds point when the defeated enemy stood over the edge",
        function()
            -- through the real enemy_defeated window (the S32 driver): the
            -- defeated enemy's point is 0.1" from the east edge, the summoned
            -- base (headless 0.75") lands at MAX - 0.75
            unit("k1", "player1", { 0, 1, 0 })
            State.players.player2.hand = { "Back for More" }
            State.players.player2.discard = { "Dead-at-Arms" }
            State.players.player2.echo = 10
            State.active_player = "player1"
            SpellsSwift.check_timing_window("enemy_defeated", {
                unit_id = "v1",
                card_name = "Shieldbearer",
                owner = "player1",
                position = { MAX - 0.1, 1, 2 },
                killer_id = "k1",
                attachments = {},
            }, function() end)
            assert.are.equal("swift_reaction", State.pending_decision and State.pending_decision.type)
            State.resolve_decision({ card_name = "Back for More" })
            assert.are.equal(
                "action_select_spell_slot_card_name",
                State.pending_decision and State.pending_decision.type,
                "the discard pick is walked"
            )
            State.resolve_decision({ card_name = "Dead-at-Arms" })
            local found = nil
            for uid, u in pairs(State.units) do
                if u.card_name == "Dead-at-Arms" then
                    found = uid
                end
            end
            assert.is_not_nil(found, "the Fallen unit deploys")
            assert.is_near(MAX - R, px(found), 0.01)
            assert.is_near(2, pz(found), 0.01)
            assert.is_true((Movement.base_in_bounds(State.units[found].position, R)))
        end
    )
end)

-- =========================================================================
-- F. Source fences
-- =========================================================================

describe("S62 CA-17 F: source fences", function()
    it("F1. Movement.clamp_to_bounds no longer exists and nothing in the build order calls it", function()
        assert.is_nil(Movement.clamp_to_bounds)
        local order = read_source("lua/_build_order.txt")
        local n = 0
        for line in order:gmatch("[^\r\n]+") do
            local f = line:gsub("^%s+", ""):gsub("%s+$", "")
            if f ~= "" and not f:match("^#") then
                local ok, src = pcall(read_source, "lua/" .. f)
                if ok then
                    n = n + 1
                    local code = strip_comments(src)
                    assert.is_nil(code:find("Movement%.clamp_to_bounds%s*%("), f .. " calls Movement.clamp_to_bounds")
                end
            end
        end
        assert.is_true(n >= 30, "the build order lists the engine: read " .. n)
    end)

    it("F2. the three writers read the stop / the place read", function()
        local src = strip_comments(read_source("lua/movement.lua"))
        local function body_of(name)
            local s = src:find("function Movement%." .. name .. "%(")
            assert.is_not_nil(s, name)
            local e = src:find("\nfunction Movement%.", s + 1) or #src
            return src:sub(s, e)
        end
        assert.truthy(body_of("force_push"):find("Movement.forced_move_stop", 1, true))
        assert.truthy(body_of("force_pull"):find("Movement.forced_move_stop", 1, true))
        local tp = body_of("teleport_unit")
        assert.truthy(tp:find("Movement.place_point_ok", 1, true))
        local pp = body_of("place_point_ok")
        assert.truthy(pp:find("Movement.base_in_bounds", 1, true))
        assert.truthy(pp:find("Movement.position_blocked_by_model", 1, true))
        assert.truthy(pp:find("circle_overlaps_region", 1, true))
    end)

    it(
        "F3. Telekinesis' filter and Amblis' filter read the place read; the two deploy defs read base_in_bounds",
        function()
            local src = strip_comments(read_source("lua/effects/spells.lua"))
            local function def_body(name)
                local s = src:find('%["' .. name .. '"%] = {')
                assert.is_not_nil(s, name)
                return src:sub(s, s + 4000)
            end
            assert.truthy(def_body("Telekinesis"):find("Movement.place_point_ok", 1, true))
            assert.truthy(def_body("Amblis Transposition"):find("Spells._amblis_fit_ok", 1, true))
            assert.truthy(def_body("Dimension Breach"):find("Movement.base_in_bounds", 1, true))
            -- S321: Mind Harvest's slot and resolver read Spells.mind_harvest_point_ok, which reads base_in_bounds
            assert.truthy(def_body("Mind Harvest"):find("Spells.mind_harvest_point_ok", 1, true))
            local mh = src:find("function Spells.mind_harvest_point_ok", 1, true)
            assert.is_not_nil(mh)
            assert.truthy(src:sub(mh, mh + 1500):find("Movement.base_in_bounds", 1, true))
            local function resolver_body(name)
                local s = src:find('_resolvers%["' .. name .. '"%]')
                assert.is_not_nil(s, name)
                return src:sub(s, s + 3000)
            end
            assert.truthy(resolver_body("amblis_transposition"):find("Movement.swap_points", 1, true))
            assert.truthy(resolver_body("dimension_breach"):find("Movement.base_in_bounds", 1, true))
            assert.truthy(resolver_body("mind_harvest"):find("Spells.mind_harvest_point_ok", 1, true))
        end
    )
end)
