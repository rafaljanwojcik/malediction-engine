-- S63 / audit CA-22: a move that CROSSES Hazardous terrain takes the tick.
--
-- WHAT WAS WRONG. SKILL_DB["Hazardous"]: "non-flying units ENTERING or starting
-- their activation on this terrain suffer 3 damage." Both handlers in
-- terrain.lua keyed on presence at one instant -- Terrain.is_on_terrain at
-- activation start and at on_move_resolved against the already-updated
-- position -- so a straight run ACROSS a Hazardous piece that ended on clear
-- ground was free. No on_move_resolved payload carried the pre-move position,
-- so a handler could not have judged the path even if it had wanted to. Amblis
-- Transposition and Swap Spellbound wrote both positions directly and fired no
-- event at all, so a swap ONTO a Hazardous piece never ticked. The tick printed
-- no chat line.
--
-- OWNER RULINGS (S63 plan mode).
--   R-S63-1: the crossing test is the swept BASE (the capsule of the chord,
--            the same test G28 uses to block a move) for move, charge, granted
--            moves, Trample Through and forced slides; a SHIFT is judged at its
--            landing point only (§6.5's "terrain effects apply only if the
--            traced shift line crosses through the terrain" is NOT implemented
--            for Hazardous -- the owner reads a shift as a hop).
--            OVERRIDDEN FOR SHIFTS in S128 (owner call 2026-11-15, RB p13): a
--            shift is judged along its traced line (traversal "line"); see
--            spec/s128_owner_calls_spec.lua item 4. E3 / E6 amended.
--   A forced slide that crosses Hazardous ticks; Place / Teleport / Swap are
--   endpoint-only (nothing traverses). One amber chat line per tick. The two
--   swaps emit on_move_resolved (forced = true, force_type = "swap").
--
-- WHAT THIS PINS.
--   P. Terrain.base_path_enters_terrain(pos_a, pos_b, radius, entry): a base
--      swept from a to b overlaps the piece's FOOTPRINT at some point it did
--      not at the origin (origin base clear; chord intersects, chord within
--      the radius of an edge), judged per footprint polygon; the landing
--      half (Terrain.base_lands_entering_terrain) is the same per polygon.
--   H. The on_move_resolved handler: `origin` + `traversal = "base"` on the
--      payload makes the crossing one more way to claim the same (piece,
--      unit) ledger slot; "none" and bare payloads are endpoint-only; Flying,
--      the ledger, the async arm, the defeat pipeline unchanged; the line.
--   E. Every production emitter carries origin + traversal with the right
--      value, through the real doors; the swaps emit; Overwatch and Trapjaw
--      do not wake on a swap.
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
local RUNNER = { acc = 0, pow = "2/1", rng = 0, spd = 8, def = 3, hp = 20 }
local R = 0.75
local TOL = 0.0015
local PIECE = "Noxious Test" -- not in CARD_DB: no card regions, so the piece is never an obstacle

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

---A square Hazardous 3 piece centred at (cx, cz) with half-width `half`
---(default 1"). No regions: the piece is a hazard, never an obstacle.
local function hazard(opts)
    opts = opts or {}
    local cx, cz = (opts.center or { 0, 0 })[1], (opts.center or { 0, 0 })[2]
    Terrain.register_terrain({
        guid = opts.guid or "haz",
        card_name = opts.card_name or PIECE,
        position = { cx, 0, cz },
        radius = (not opts.strip) and (opts.half or 1.0) or nil,
        -- S185 (amended on purpose): `strip` = the same width in x, but running the
        -- board's whole depth in z, so no route round it fits the move: since S185 a
        -- legal chord across a hazard that a dry route can avoid is walked round it
        footprint = opts.strip and Geometry.make_footprint({
            {
                { cx - (opts.half or 1.0), -12 },
                { cx + (opts.half or 1.0), -12 },
                { cx + (opts.half or 1.0), 12 },
                { cx - (opts.half or 1.0), 12 },
            },
        }, { cx, 0 }, 0) or nil,
        regions = {},
        skills = { { name = "Hazardous", level = opts.level or 3 } },
    })
    return State.terrain_pieces[#State.terrain_pieces]
end

local function open_activation(id)
    local res = Actions.begin_activation(id)
    assert.is_true(res and res.valid or false, "fixture: the activation must open: " .. tostring(res and res.reason))
end

local function capture_prints()
    local lines = {}
    lines.colors = {}
    _G.printToAll = function(msg, col)
        table.insert(lines, tostring(msg))
        lines.colors[#lines] = col
    end
    return lines
end

local function color_of(lines, needle)
    for i, l in ipairs(lines) do
        if string.find(l, needle, 1, true) then
            return lines.colors[i]
        end
    end
    return nil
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

---Record every on_move_resolved payload after the terrain handler has run.
local function spy_moves()
    local seen = {}
    Events.on("on_move_resolved", function(data)
        table.insert(seen, data)
    end, { source_id = "s63_spy", priority = 4 })
    return seen
end

---Fire a move event the way a sweeping emitter does: the unit is already at
---`dest`, the payload names where it came from.
local function fire_move(uid, origin, dest, extra)
    State.units[uid].position = { dest[1], dest[2], dest[3] }
    local payload = { unit_id = uid, origin = origin, destination = dest }
    for k, v in pairs(extra or {}) do
        payload[k] = v
    end
    Events.fire("on_move_resolved", payload)
    return payload
end

-- =========================================================================
-- P. The path read
-- =========================================================================

describe("S63 CA-22 P: Terrain.base_path_enters_terrain", function()
    it("P1. a chord straight through the piece, landing clear, enters it", function()
        local e = hazard()
        assert.is_true(Terrain.base_path_enters_terrain({ -4, 1, 0 }, { 4, 1, 0 }, R, e))
    end)

    it(
        'P2. a rim-only pass counts: the chord 0.01" inside the radius of the edge enters, 0.01" outside does not',
        function()
            local e = hazard()
            assert.is_true(Terrain.base_path_enters_terrain({ -4, 1, 1 + R - 0.01 }, { 4, 1, 1 + R - 0.01 }, R, e))
            assert.is_false(Terrain.base_path_enters_terrain({ -4, 1, 1 + R + 0.01 }, { 4, 1, 1 + R + 0.01 }, R, e))
        end
    )

    it('P3. the radius matters: the same chord 1.2" off the edge clears at 0.75" and enters at 1.5"', function()
        local e = hazard()
        assert.is_false(Terrain.base_path_enters_terrain({ -4, 1, 2.2 }, { 4, 1, 2.2 }, 0.75, e))
        assert.is_true(Terrain.base_path_enters_terrain({ -4, 1, 2.2 }, { 4, 1, 2.2 }, 1.5, e))
    end)

    it("P4. a unit whose base already overlaps the piece at the origin is not ENTERING it", function()
        local e = hazard()
        assert.is_false(Terrain.base_path_enters_terrain({ 0.5, 1, 0 }, { 4, 1, 0 }, R, e), "centre inside")
        assert.is_false(Terrain.base_path_enters_terrain({ -1.5, 1, 0 }, { 4, 1, 0 }, R, e), "rim clipping")
        assert.is_false(Terrain.base_path_enters_terrain({ -1.5, 1, 0 }, { 0, 1, 0 }, R, e), "deeper in")
    end)

    it(
        "P5. a chord that stops short of the edge but lands with the base on it enters (within r of the edge)",
        function()
            local e = hazard()
            -- centre -1.5: the chord never reaches the edge at -1, the rim does
            assert.is_true(Terrain.base_path_enters_terrain({ -4, 1, 0 }, { -1.5, 1, 0 }, R, e))
        end
    )

    it("P6. NaN or missing positions, a missing piece and a zero-length chord off the piece read false", function()
        local e = hazard()
        assert.is_false(Terrain.base_path_enters_terrain({ 0 / 0, 1, 0 }, { 4, 1, 0 }, R, e))
        assert.is_false(Terrain.base_path_enters_terrain({ -4, 1, 0 }, { 4, 1, 0 / 0 }, R, e))
        assert.is_false(Terrain.base_path_enters_terrain(nil, { 4, 1, 0 }, R, e))
        assert.is_false(Terrain.base_path_enters_terrain({ -4, 1, 0 }, nil, R, e))
        assert.is_false(Terrain.base_path_enters_terrain({ -4, 1, 0 }, { 4, 1, 0 }, R, nil))
        assert.is_false(Terrain.base_path_enters_terrain({ -4, 1, 0 }, { -4, 1, 0 }, R, e))
    end)

    it("P7. a chord whose swept box misses the piece reads false", function()
        local e = hazard()
        assert.is_false(Terrain.base_path_enters_terrain({ -4, 1, 5 }, { 4, 1, 5 }, R, e))
        assert.is_false(Terrain.base_path_enters_terrain({ 3, 1, -4 }, { 3, 1, 4 }, R, e))
    end)

    it("P8. a diagonal chord clipping one corner with the rim enters", function()
        local e = hazard()
        -- the corner (1, 1); the line x + z = 2.9 passes 0.636" from it: within 0.75, outside 0.6
        assert.is_true(Terrain.base_path_enters_terrain({ -1, 1, 3.9 }, { 3.9, 1, -1 }, R, e))
        assert.is_false(Terrain.base_path_enters_terrain({ -1, 1, 3.9 }, { 3.9, 1, -1 }, 0.6, e))
    end)

    it("P9. the piece's keyed {x, y, z} position shape is read like the array shape", function()
        local e = hazard()
        assert.is_true(Terrain.base_path_enters_terrain({ x = -4, y = 1, z = 0 }, { x = 4, y = 1, z = 0 }, R, e))
    end)

    it(
        "P2b. a chord EXACTLY r from the edge is a tangent and counts (as circle_overlaps_footprint counts it)",
        function()
            -- review lens A: the <= was unpinned
            local e = hazard()
            assert.is_true(Terrain.base_path_enters_terrain({ -4, 1, 1 + R }, { 4, 1, 1 + R }, R, e))
            assert.is_true(Geometry.circle_overlaps_footprint({ 0, 1 + R }, R, Terrain._ensure_footprint(e)))
        end
    )

    it(
        "P10. a two-blob piece is judged per polygon: a rim clipping blob 1 at the origin does not exempt blob 2",
        function()
            -- review lens A: a probed footprint is one convex hull per blob
            local fp = Geometry.make_footprint({
                { { -1, -1 }, { 1, -1 }, { 1, 1 }, { -1, 1 } },
                { { 4, -1 }, { 6, -1 }, { 6, 1 }, { 4, 1 } },
            }, { 0, 0 }, 0)
            Terrain.register_terrain({
                guid = "blobs",
                card_name = PIECE,
                position = { 0, 0, 0 },
                footprint = fp,
                regions = {},
                skills = { { name = "Hazardous", level = 3 } },
            })
            local e = State.terrain_pieces[#State.terrain_pieces]
            assert.is_true(Terrain.base_path_enters_terrain({ 1.5, 1, 0 }, { 9, 1, 0 }, R, e), "blob 2 is entered")
            assert.is_false(Terrain.base_path_enters_terrain({ 1.5, 1, 0 }, { 2.5, 1, 0 }, R, e), "leaving blob 1 only")
            assert.is_true(Terrain.base_path_enters_terrain({ 2.5, 1, 0 }, { 9, 1, 0 }, R, e))
        end
    )
end)

-- =========================================================================
-- H. The handler
-- =========================================================================

describe("S63 CA-22 H: the Hazardous move handler reads the path", function()
    before_each(function()
        stub_bridge_radius(R)
    end)

    it("H1. a payload with origin + traversal base crossing the piece and landing clear ticks once", function()
        hazard()
        local uid = unit("u", "player1", { -4, 1, 0 })
        fire_move(uid, { -4, 1, 0 }, { 4, 1, 0 }, { traversal = "base" })
        assert.are.equal(17, State.units[uid].health)
    end)

    it("H2. the same chord with traversal none is endpoint-only: nothing", function()
        hazard()
        local uid = unit("u", "player1", { -4, 1, 0 })
        fire_move(uid, { -4, 1, 0 }, { 4, 1, 0 }, { traversal = "none" })
        assert.are.equal(20, State.units[uid].health)
    end)

    it("H2b. origin without traversal is endpoint-only too (a bare-ish payload)", function()
        hazard()
        local uid = unit("u", "player1", { -4, 1, 0 })
        fire_move(uid, { -4, 1, 0 }, { 4, 1, 0 })
        assert.are.equal(20, State.units[uid].health)
    end)

    it("H3. a bare payload keeps today's rule: off the piece nothing, on the piece the tick", function()
        hazard()
        local uid = unit("u", "player1", { 4, 1, 0 })
        Events.fire("on_move_resolved", { unit_id = uid })
        assert.are.equal(20, State.units[uid].health)
        State.units[uid].position = { 0.5, 1, 0 }
        Events.fire("on_move_resolved", { unit_id = uid })
        assert.are.equal(17, State.units[uid].health)
    end)

    it("H4. a chord crossing two pieces ticks once per piece", function()
        hazard({ guid = "h1", center = { 0, 0 } })
        hazard({ guid = "h2", center = { 4, 0 } })
        local uid = unit("u", "player1", { -4, 1, 0 })
        fire_move(uid, { -4, 1, 0 }, { 8, 1, 0 }, { traversal = "base" })
        assert.are.equal(14, State.units[uid].health)
    end)

    it("H5. a chord that crosses AND lands on the same piece ticks once", function()
        hazard()
        local uid = unit("u", "player1", { -4, 1, 0 })
        fire_move(uid, { -4, 1, 0 }, { 0.5, 1, 0 }, { traversal = "base" })
        assert.are.equal(17, State.units[uid].health)
    end)

    it("H6. a Flying unit crossing is immune", function()
        hazard()
        local uid = unit("u", "player1", { -4, 1, 0 }, { skills = { { name = "Flying", level = 1 } } })
        fire_move(uid, { -4, 1, 0 }, { 4, 1, 0 }, { traversal = "base" })
        assert.are.equal(20, State.units[uid].health)
    end)

    it("H7. inside an activation the (piece, unit) ledger holds: a re-crossing is free, a second unit pays", function()
        hazard()
        local a = unit("a", "player1", { -4, 1, 0 })
        local b = unit("b", "player1", { -4, 1, 3 })
        open_activation(a)
        fire_move(a, { -4, 1, 0 }, { 4, 1, 0 }, { traversal = "base" })
        fire_move(a, { 4, 1, 0 }, { -4, 1, 0 }, { traversal = "base" })
        assert.are.equal(17, State.units[a].health)
        fire_move(b, { -4, 1, 3 }, { 4, 1, 0.2 }, { traversal = "base" })
        assert.are.equal(17, State.units[b].health)
    end)

    it("H8. outside an activation there is no ledger: every crossing lands", function()
        hazard()
        local uid = unit("u", "player1", { -4, 1, 0 })
        State.current_activation = nil
        fire_move(uid, { -4, 1, 0 }, { 4, 1, 0 }, { traversal = "base" })
        fire_move(uid, { 4, 1, 0 }, { -4, 1, 0 }, { traversal = "base" })
        assert.are.equal(14, State.units[uid].health)
    end)

    it("H9. the crossing tick defers onto an offered continuations queue exactly like the endpoint tick", function()
        hazard()
        local uid = unit("u", "player1", { -4, 1, 0 })
        local payload = fire_move(uid, { -4, 1, 0 }, { 4, 1, 0 }, { traversal = "base", continuations = {} })
        assert.are.equal(20, State.units[uid].health, "nothing lands during the fire")
        assert.are.equal(1, #payload.continuations)
        local tail = 0
        Events.drain_continuations(payload.continuations, function()
            tail = tail + 1
        end, "s63")
        assert.are.equal(17, State.units[uid].health)
        assert.are.equal(1, tail)
    end)

    it("H10. a lethal crossing runs the defeat pipeline", function()
        hazard()
        local uid = unit("u", "player1", { -4, 1, 0 }, { health = 3 })
        fire_move(uid, { -4, 1, 0 }, { 4, 1, 0 }, { traversal = "base" })
        assert.is_nil(State.units[uid], "the mover is defeated, not a 0-HP ghost")
    end)

    it(
        "H11. one deep-amber line per tick, with the verb that fits: crosses / enters / starts its activation on",
        function()
            local lines = capture_prints()
            hazard()
            local uid = unit("u", "player1", { -4, 1, 0 }, { card_name = "Runner" })
            State.current_activation = nil
            fire_move(uid, { -4, 1, 0 }, { 4, 1, 0 }, { traversal = "base" })
            assert.are.equal(1, count_lines(lines, "Runner crosses " .. PIECE .. " — Hazardous 3"))
            State.units[uid].position = { 0.5, 1, 0 }
            Events.fire("on_move_resolved", { unit_id = uid })
            assert.are.equal(1, count_lines(lines, "Runner enters " .. PIECE .. " — Hazardous 3"))
            open_activation(uid)
            assert.are.equal(1, count_lines(lines, "Runner starts its activation on " .. PIECE .. " — Hazardous 3"))
            assert.are.equal(11, State.units[uid].health)
            -- the deeper amber, distinct from the refusal amber {1, 0.7, 0.4}
            local col = color_of(lines, "Runner crosses")
            assert.are.same({ r = 1, g = 0.6, b = 0.2 }, col)
        end
    )

    it("H11b. the line is printed on the async arm too, once, before the damage lands", function()
        local lines = capture_prints()
        hazard()
        local uid = unit("u", "player1", { -4, 1, 0 }, { card_name = "Runner" })
        local payload = fire_move(uid, { -4, 1, 0 }, { 4, 1, 0 }, { traversal = "base", continuations = {} })
        Events.drain_continuations(payload.continuations, function() end, "s63")
        assert.are.equal(1, count_lines(lines, "Runner crosses " .. PIECE))
        assert.are.equal(17, State.units[uid].health)
    end)

    it("H11c. a Flying unit or a ledger-held re-entry prints nothing", function()
        local lines = capture_prints()
        hazard()
        local f = unit("f", "player1", { -4, 1, 0 }, { skills = { { name = "Flying", level = 1 } } })
        fire_move(f, { -4, 1, 0 }, { 4, 1, 0 }, { traversal = "base" })
        local a = unit("a", "player1", { -4, 1, 3 })
        open_activation(a)
        fire_move(a, { -4, 1, 3 }, { 4, 1, 0 }, { traversal = "base" })
        fire_move(a, { 4, 1, 0 }, { -4, 1, 0 }, { traversal = "base" })
        assert.are.equal(1, count_lines(lines, "Hazardous 3"))
    end)

    it("H12. a payload without destination reads the unit's position as the far end", function()
        hazard()
        local uid = unit("u", "player1", { -4, 1, 0 })
        State.units[uid].position = { 4, 1, 0 }
        Events.fire("on_move_resolved", { unit_id = uid, origin = { -4, 1, 0 }, traversal = "base" })
        assert.are.equal(17, State.units[uid].health)
    end)

    it("H11d. the line is printed BEFORE the damage lands, on both arms", function()
        -- review lens A: the order was unpinned; a lethal sync tick would
        -- otherwise name a defeated unit by its id after the defeat output
        local lines = capture_prints()
        hazard()
        local uid = unit("u", "player1", { -4, 1, 0 }, { card_name = "Runner" })
        State.current_activation = nil
        local orig = Combat.apply_damage
        local seen_at_damage = {}
        Combat.apply_damage = function(...)
            table.insert(seen_at_damage, count_lines(lines, "Runner crosses"))
            return orig(...)
        end
        fire_move(uid, { -4, 1, 0 }, { 4, 1, 0 }, { traversal = "base" })
        local payload = fire_move(uid, { 4, 1, 0 }, { -4, 1, 0 }, { traversal = "base", continuations = {} })
        Events.drain_continuations(payload.continuations, function() end, "s63")
        Combat.apply_damage = orig
        assert.are.same({ 1, 2 }, seen_at_damage)
        assert.are.equal(14, State.units[uid].health)
    end)

    it("H11e. the async arm announces nothing for a unit an earlier queued tick already defeated", function()
        -- review lens C: two pieces crossed, the first tick lethal
        local lines = capture_prints()
        hazard({ guid = "h1", center = { 0, 0 } })
        hazard({ guid = "h2", center = { 4, 0 } })
        local uid = unit("u", "player1", { -4, 1, 0 }, { card_name = "Runner", health = 3 })
        local payload = fire_move(uid, { -4, 1, 0 }, { 8, 1, 0 }, { traversal = "base", continuations = {} })
        assert.are.equal(2, #payload.continuations)
        local tail = 0
        Events.drain_continuations(payload.continuations, function()
            tail = tail + 1
        end, "s63")
        assert.is_nil(State.units[uid])
        assert.are.equal(1, count_lines(lines, "Hazardous 3"))
        assert.are.equal(1, tail)
    end)

    it(
        "H14. a unit whose base already overlapped the piece at the origin is not entering it, whatever the endpoint",
        function()
            -- review lens A: a push shuffling a unit WITHIN the piece charged it
            -- while a push carrying it off did not; neither is an entry
            hazard()
            local uid = unit("u", "player1", { 0.5, 1, 0 })
            State.current_activation = nil
            fire_move(uid, { 0.5, 1, 0 }, { 0, 1, 0 }, { traversal = "base" })
            assert.are.equal(20, State.units[uid].health, "a shuffle within the piece")
            fire_move(uid, { 0, 1, 0 }, { 4, 1, 0 }, { traversal = "base" })
            assert.are.equal(20, State.units[uid].health, "leaving it")
            fire_move(uid, { 4, 1, 0 }, { 0.5, 1, 0 }, { traversal = "none" })
            assert.are.equal(17, State.units[uid].health, "a hop back onto it enters")
            -- the rim-clipping origin counts as on it too
            fire_move(uid, { -1.5, 1, 0 }, { 0, 1, 0 }, { traversal = "none" })
            assert.are.equal(17, State.units[uid].health, "a rim already clipping the piece is not entering")
            -- a bare payload has no origin and keeps the endpoint rule
            State.units[uid].position = { 0, 1, 0 }
            Events.fire("on_move_resolved", { unit_id = uid })
            assert.are.equal(14, State.units[uid].health)
        end
    )

    it(
        "H14b. on a two-blob piece a unit standing on blob 1 that lands on blob 2 ENTERED blob 2 (path or hop)",
        function()
            -- verifier: the landing exemption read the whole footprint while the
            -- path rule read per blob, so a hop onto the second blob was free
            local fp = Geometry.make_footprint({
                { { -1, -1 }, { 1, -1 }, { 1, 1 }, { -1, 1 } },
                { { 4, -1 }, { 6, -1 }, { 6, 1 }, { 4, 1 } },
            }, { 0, 0 }, 0)
            Terrain.register_terrain({
                guid = "blobs",
                card_name = PIECE,
                position = { 0, 0, 0 },
                footprint = fp,
                regions = {},
                skills = { { name = "Hazardous", level = 3 } },
            })
            local uid = unit("u", "player1", { 0.5, 1, 0 })
            State.current_activation = nil
            fire_move(uid, { 0.5, 1, 0 }, { 5, 1, 0 }, { traversal = "base" })
            assert.are.equal(17, State.units[uid].health, "swept onto blob 2")
            fire_move(uid, { 5, 1, 0 }, { 0.5, 1, 0 }, { traversal = "none" })
            assert.are.equal(14, State.units[uid].health, "hopped back onto blob 1")
            fire_move(uid, { 0.5, 1, 0 }, { 0, 1, 0 }, { traversal = "none" })
            assert.are.equal(14, State.units[uid].health, "a shuffle within blob 1 is still free")
        end
    )

    it(
        "H13. the crossing is measured with the unit's real base (a wide standee clips what a narrow one clears)",
        function()
            hazard()
            local uid = unit("u", "player1", { -4, 1, 2.2 })
            fire_move(uid, { -4, 1, 2.2 }, { 4, 1, 2.2 }, { traversal = "base" })
            assert.are.equal(20, State.units[uid].health, "0.75 clears")
            stub_bridge_radius(1.5)
            fire_move(uid, { -4, 1, 2.2 }, { 4, 1, 2.2 }, { traversal = "base" })
            assert.are.equal(17, State.units[uid].health, "1.5 clips")
        end
    )
end)

-- =========================================================================
-- E. The emitters
-- =========================================================================

describe("S63 CA-22 E: every emitter says where it came from and how", function()
    before_each(function()
        stub_bridge_radius(R)
    end)

    local function last_for(seen, uid)
        for i = #seen, 1, -1 do
            if seen[i].unit_id == uid then
                return seen[i]
            end
        end
        return nil
    end

    it("E1. a paid move across the piece ticks and lands beyond it; the payload carries origin + base", function()
        hazard({ strip = true })
        local seen = spy_moves()
        local uid = unit("A", "player1", { -3, 1, 0 }, { stats = RUNNER })
        open_activation(uid)
        Phases._action_move(uid, { 3, 1, 0 })
        assert.is_near(3, px(uid), TOL)
        assert.are.equal(17, State.units[uid].health)
        local p = last_for(seen, uid)
        assert.is_near(-3, p.origin[1] or p.origin.x, TOL)
        assert.are.equal("base", p.traversal)
    end)

    it("E1b. a move whose mover was pushed by a free hit emits the post-push point with traversal none", function()
        hazard({ center = { 0, 4 } }) -- off every chord in this example
        local seen = spy_moves()
        local uid = unit("A", "player1", { -3, 1, 0 }, { stats = RUNNER })
        unit(
            "foe",
            "player2",
            { -3, 1, -1.6 },
            { stats = { acc = 10, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 20 } }
        )
        Engagement.update()
        assert.is_true(Engagement.is_engaged(uid), "fixture: the mover must be engaged")
        -- emulate a free-hit handler that force-moved the mover (a Knockback)
        Events.on("on_retaliation_resolved", function()
            if State.units[uid] then
                State.units[uid].position = { -3, 1, 2.5 }
            end
        end, { source_id = "s63_push", priority = 3 })
        open_activation(uid)
        Phases._action_move(uid, { 3, 1, 0 })
        local p = last_for(seen, uid)
        assert.is_not_nil(p, "the move still emitted")
        assert.is_near(2.5, p.destination[3] or p.destination.z, TOL, "the post-push point is the destination")
        assert.are.equal("none", p.traversal)
        assert.is_near(-3, p.origin[1] or p.origin.x, TOL)
    end)

    it("E2. a charge's run across the piece ticks; the payload carries origin + base", function()
        hazard()
        local seen = spy_moves()
        local uid = unit("A", "player1", { -3, 1, 0 })
        unit("T", "player2", { 3.5, 1, 0 })
        open_activation(uid)
        Phases._action_charge_execute(uid, "T", { 2.0, 1, 0 })
        assert.is_near(2.0, px(uid), TOL)
        assert.are.equal(17, State.units[uid].health)
        local p = last_for(seen, uid)
        assert.is_true(p.charge == true)
        assert.is_near(-3, p.origin[1] or p.origin.x, TOL)
        assert.are.equal("base", p.traversal)
    end)

    it(
        "E3. a shift across the piece ticks (S128: its traced line crosses it), traversal line, origin carried",
        function()
            -- S128 amendment (owner call 2026-11-15, overriding R-S63-1 for shifts):
            -- July 2026 rulebook p13 "Terrain effects will only apply to a shifting
            -- unit if the line traced for the shift crosses through the terrain."
            hazard()
            local seen = spy_moves()
            local uid = unit("A", "player1", { -3, 1, 0 }, { stats = RUNNER })
            open_activation(uid)
            Phases._action_shift(uid, { 3, 1, 0 })
            assert.is_near(3, px(uid), TOL)
            assert.are.equal(17, State.units[uid].health)
            local p = last_for(seen, uid)
            assert.is_true(p.shift == true)
            assert.are.equal("line", p.traversal)
            assert.is_near(-3, p.origin[1] or p.origin.x, TOL)
        end
    )

    it("E3b. a shift ENDING on the piece still ticks (the endpoint rule)", function()
        local lines = capture_prints()
        hazard()
        local uid = unit("A", "player1", { -3, 1, 0 }, { stats = RUNNER })
        open_activation(uid)
        Phases._action_shift(uid, { 0.5, 1, 0 })
        assert.are.equal(17, State.units[uid].health)
        assert.are.equal(1, count_lines(lines, "enters " .. PIECE))
    end)

    it("E4. a granted move across the piece ticks (through the async arm) with origin + base", function()
        hazard({ strip = true })
        local seen = spy_moves()
        local granter = unit("G", "player1", { 10, 1, 10 })
        local mover = unit("M", "player1", { -3, 1, 0 }, { stats = RUNNER })
        open_activation(granter)
        table.insert(State.current_activation.granted_actions, { unit_id = mover, action = "move", ap_budget = 2 })
        local result
        Actions.execute_granted_move(mover, { 3, 1, 0 }, function(r)
            result = r
        end)
        assert.is_true(result and result.valid or false, tostring(result and result.reason))
        assert.are.equal(17, State.units[mover].health)
        local p = last_for(seen, mover)
        assert.is_near(-3, p.origin[1] or p.origin.x, TOL)
        assert.are.equal("base", p.traversal)
    end)

    it("E5. a granted AP action's move across the piece ticks with origin + base", function()
        hazard({ strip = true })
        local seen = spy_moves()
        local granter = unit("G", "player1", { 10, 1, 10 })
        local mover = unit("M", "player1", { -3, 1, 0 }, { stats = RUNNER })
        open_activation(granter)
        table.insert(
            State.current_activation.granted_actions,
            { unit_id = mover, action = "ap_action", ap_budget = 2, ap_spent = 0 }
        )
        local result
        Actions.execute_granted_ap_action(mover, "move", { destination = { 3, 1, 0 } }, function(r)
            result = r
        end)
        assert.is_true(result and result.valid or false, tostring(result and result.reason))
        assert.are.equal(17, State.units[mover].health)
        local p = last_for(seen, mover)
        assert.is_near(-3, p.origin[1] or p.origin.x, TOL)
        assert.are.equal("base", p.traversal)
    end)

    it("E6. Trample Through is printed as a SHIFT: its line over the piece ticks (S128), origin carried", function()
        -- S128 amendment (RB p13, quoted at E3; R-S63-1 overridden for shifts).
        -- review lenses A / B / C: the first cut swept it; the card reads
        -- "an ally performs a shift"
        hazard()
        local seen = spy_moves()
        local caster = unit("C", "player1", { -8, 1, -5 })
        unit("tt", "player1", { -3, 1, 0 }, { stats = RUNNER })
        open_activation(caster)
        local def = Spells.DEFINITIONS["Trample Through"]
        Spells._resolvers["trample_through"](def, { "tt", { 3, 1, 0 } }, "player1", function() end)
        assert.is_near(3, px("tt"), TOL)
        assert.are.equal(17, State.units.tt.health)
        local p = last_for(seen, "tt")
        assert.is_near(-3, p.origin[1] or p.origin.x, TOL)
        assert.are.equal("line", p.traversal)
        -- ending ON the piece crosses it too -- but the once-per-activation
        -- ledger (this unit, this piece) is already spent
        Spells._resolvers["trample_through"](def, { "tt", { 0.5, 1, 0 } }, "player1", function() end)
        assert.are.equal(17, State.units.tt.health)
    end)

    it(
        "E12. Rush of Salvation's run across the piece ticks the absorber (origin + base); Overwatch is OFFERED",
        function()
            -- review lenses A / C: the run wrote the position and fired nothing.
            -- S72 A2 (register S-20, the deferred half): FLIPPED. The run used to
            -- carry `reactions = false` and this pinned zero Overwatch prompts;
            -- the resolver now yields to the holder the Trample Through way and
            -- the crossing tick drains AFTER the Overwatch chain. Driven by hand
            -- (no auto-resolver, no die override): the auto-resolver answers an
            -- enqueued Overwatch prompt inline during the fire, a shape no seat
            -- can produce. Full matrix: spec/s72_rush_overwatch_spec.lua.
            hazard({ center = { -3.5, 0 }, strip = true })
            local seen = spy_moves()
            local atk = unit("u1", "player1", { 0.5, 1, 2.0 })
            unit("t1", "player2", { 0.5, 1, 0 }, { health = 10, max_health = 10 })
            unit("a1", "player2", { -6, 1, 0 }, { stats = RUNNER, health = 15, max_health = 15 })
            unit("ow", "player1", { -1, 1, 4 }, {
                skills = { { name = "Overwatch", level = 2 } },
                stats = { acc = 0, pow = "4/2", rng = 8, spd = 4, def = 3, hp = 10 },
            })
            open_activation(atk)
            give_spell("player2", "Rush of Salvation", 10)
            Combat._die_override = nil
            Combat._die_override_persist = false
            Actions.perform_attack(atk, "t1", "melee", function() end)
            assert.are.equal("swift_reaction", State.pending_decision and State.pending_decision.type)
            State.resolve_decision({ card_name = "Rush of Salvation", targets = { "a1", { -1.2, 1, 0 } } })
            assert.is_near(-1.2, px("a1"), TOL, "the absorber ran")
            local p = last_for(seen, "a1")
            assert.is_not_nil(p, "the run emitted")
            assert.is_near(-6, p.origin[1] or p.origin.x, TOL)
            assert.are.equal("base", p.traversal)
            assert.is_nil(p.reactions)
            assert.are.equal(
                "overwatch",
                State.pending_decision and State.pending_decision.type,
                "the holder is offered"
            )
            assert.are.equal("player1", State.pending_decision.player_key)
            assert.are.equal(15, State.units.a1.health, "the crossing waits for the Overwatch chain")
            State.resolve_decision({ overwatch = false })
            assert.are.equal(12, State.units.a1.health, "3 for the crossing")
            assert.are.equal("die_roll", State.pending_decision and State.pending_decision.type)
            State.resolve_decision(1) -- a critical graze: exactly 1 damage, absorbed
            assert.are.equal(10, State.units.t1.health, "the defender took nothing")
            assert.are.equal(11, State.units.a1.health, "1 absorbed + 3 for the crossing")
        end
    )

    it("E12b. a LETHAL Rush of Salvation crossing defeats the absorber and the hit lands on the defender", function()
        -- verifier: no example drove a lethal crossing; the dead-absorber
        -- return and actions.lua's liveness read are pinned together here
        local lines = capture_prints()
        hazard({ center = { -3.5, 0 }, strip = true })
        local atk = unit("u1", "player1", { 0.5, 1, 2.0 })
        unit("t1", "player2", { 0.5, 1, 0 }, { health = 10, max_health = 10 })
        unit("a1", "player2", { -6, 1, 0 }, { stats = RUNNER, health = 3, max_health = 15 })
        open_activation(atk)
        give_spell("player2", "Rush of Salvation", 10)
        State._decision_auto_resolver = function(d)
            if d.type == "swift_reaction" then
                return { card_name = "Rush of Salvation", targets = { "a1", { -1.2, 1, 0 } } }
            end
            return nil
        end
        Combat._die_override = 1
        Actions.perform_attack(atk, "t1", "melee", function() end)
        assert.is_nil(State.units.a1, "the absorber died crossing the piece")
        assert.are.equal(9, State.units.t1.health, "the critical graze landed on the defender")
        assert.are.equal(1, count_lines(lines, "crosses " .. PIECE))
        assert.are.equal(0, count_lines(lines, "absorb"))
    end)

    it(
        "E13. a granted move whose mover was pushed by the free hit is interrupted at the push spot (R-S52-1)",
        function()
            -- review lens A: the granted door wrote the destination anyway and
            -- judged a chord nobody validated
            local lines = capture_prints()
            hazard({ center = { 0, 4 } })
            local seen = spy_moves()
            local granter = unit("G", "player1", { 10, 1, 10 })
            local mover = unit("M", "player1", { -3, 1, 0 }, { stats = RUNNER })
            unit(
                "foe",
                "player2",
                { -3, 1, -1.6 },
                { stats = { acc = 10, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 20 } }
            )
            Engagement.update()
            assert.is_true(Engagement.is_engaged(mover), "fixture: the mover must be engaged")
            Events.on("on_retaliation_resolved", function()
                if State.units[mover] then
                    State.units[mover].position = { -3, 1, 2.5 }
                end
            end, { source_id = "s63_push", priority = 3 })
            open_activation(granter)
            table.insert(State.current_activation.granted_actions, { unit_id = mover, action = "move", ap_budget = 2 })
            local result
            Actions.execute_granted_move(mover, { 3, 1, 0 }, function(r)
                result = r
            end)
            assert.is_true(result and result.valid or false, tostring(result and result.reason))
            assert.is_near(-3, px("M"), TOL, "the planned destination was not written")
            assert.is_near(2.5, State.units.M.position[3] or State.units.M.position.z, TOL)
            local p = last_for(seen, mover)
            assert.are.equal("none", p.traversal)
            assert.is_near(0, p.origin[3] or p.origin.z, TOL, "origin is the pre-retaliation point")
            assert.are.equal(1, count_lines(lines, "Granted move interrupted"))
        end
    )

    it(
        "E14. the active unit defeated INSIDE a grant (a granted swap onto lethal Hazardous) hands the seat off",
        function()
            -- review lens B: the grant drain's terminal ran the bare action
            -- prompt, which returns early with no activation -- a frozen turn
            hazard()
            local act = unit("act", "player1", { -3, 1, 0 }, { card_name = "Arcane Sentinel", health = 3 })
            unit("nariev", "player1", { 0, 1, 0 }, { skills = { { name = "Swap Spellbound", level = 1 } } })
            unit("foe", "player2", { 10, 1, 10 }) -- the seat the turn must pass to
            open_activation(act)
            give_spell("player1", "Adrenaline Rush", 10)
            Phases._action_spell("player1", "Adrenaline Rush", { "nariev" })
            local seen_types = {}
            local function note()
                table.insert(seen_types, tostring(State.pending_decision and State.pending_decision.type))
            end
            note()
            State.resolve_decision({ action = "skill", skill_name = "Swap Spellbound" })
            note()
            State.resolve_decision({ target_id = "act" })
            note()
            assert.is_nil(
                State.units.act,
                "the active unit died on the piece; prompts: " .. table.concat(seen_types, " > ")
            )
            assert.is_nil(State.current_activation)
            assert.are.equal("action_select_unit", State.pending_decision and State.pending_decision.type, "handed off")
            assert.are.equal("player2", State.pending_decision and State.pending_decision.player_key)
        end
    )

    it("E14b. the hand-off after a grant death QUEUES behind a prompt the defeat itself raised", function()
        -- verifier: `{ queue = true }` is observable -- without it the hand-off
        -- displaced the owed prompt and the queue was empty
        hazard()
        local act = unit("act", "player1", { -3, 1, 0 }, { card_name = "Arcane Sentinel", health = 3 })
        unit("nariev", "player1", { 0, 1, 0 }, { skills = { { name = "Swap Spellbound", level = 1 } } })
        unit("foe", "player2", { 10, 1, 10 })
        Events.on("on_unit_defeated", function(data)
            if data.unit_id == "act" then
                State.set_pending_decision({ type = "s63_probe_prompt", player_key = "player1" })
            end
        end, { source_id = "s63_probe", priority = 3 })
        open_activation(act)
        give_spell("player1", "Adrenaline Rush", 10)
        Phases._action_spell("player1", "Adrenaline Rush", { "nariev" })
        State.resolve_decision({ action = "skill", skill_name = "Swap Spellbound" })
        State.resolve_decision({ target_id = "act" })
        assert.is_nil(State.units.act)
        assert.are.equal(
            "s63_probe_prompt",
            State.pending_decision and State.pending_decision.type,
            "the owed prompt holds the slot"
        )
        local queued = {}
        for _, e in ipairs(State._decision_queue or {}) do
            table.insert(queued, tostring(e.type or (e.decision and e.decision.type) or (e.data and e.data.type)))
        end
        assert.is_true(#queued >= 1, "the hand-off's unit picker is queued behind it: " .. table.concat(queued, ","))
    end)

    it("E7. a push across the piece ticks (outside an activation) with origin + base + forced", function()
        hazard()
        local seen = spy_moves()
        local uid = unit("A", "player1", { -3, 1, 0 })
        State.current_activation = nil
        local res = Movement.force_push(uid, { -6, 1, 0 }, 6)
        assert.is_true(res.moved)
        assert.is_near(3, px(uid), TOL)
        assert.are.equal(17, State.units[uid].health)
        local p = last_for(seen, uid)
        assert.is_true(p.forced == true)
        assert.are.equal("push", p.force_type)
        assert.is_near(-3, p.origin[1] or p.origin.x, TOL)
        assert.are.equal("base", p.traversal)
    end)

    it("E7b. a pull across the piece ticks with origin + base", function()
        hazard()
        local seen = spy_moves()
        local uid = unit("A", "player1", { 3, 1, 0 })
        State.current_activation = nil
        local res = Movement.force_pull(uid, { -9, 1, 0 }, 6, 0)
        assert.is_true(res.moved)
        assert.is_near(-3, px(uid), TOL)
        assert.are.equal(17, State.units[uid].health)
        local p = last_for(seen, uid)
        assert.are.equal("pull", p.force_type)
        assert.is_near(3, p.origin[1] or p.origin.x, TOL)
        assert.are.equal("base", p.traversal)
    end)

    it("E7c. a push that stops ON the piece ticks once (crossing and landing are one entry)", function()
        hazard()
        local uid = unit("A", "player1", { -3, 1, 0 })
        State.current_activation = nil
        Movement.force_push(uid, { -6, 1, 0 }, 3.2)
        assert.is_near(0.2, px(uid), TOL)
        assert.are.equal(17, State.units[uid].health)
    end)

    it("E8. a teleport OVER the piece is a Place: no tick, traversal none; onto it, the endpoint tick", function()
        hazard()
        local seen = spy_moves()
        local uid = unit("A", "player1", { -3, 1, 0 })
        State.current_activation = nil
        Movement.teleport_unit(uid, { 3, 1, 0 })
        assert.are.equal(20, State.units[uid].health)
        local p = last_for(seen, uid)
        assert.are.equal("teleport", p.force_type)
        assert.are.equal("none", p.traversal)
        assert.is_near(-3, p.origin[1] or p.origin.x, TOL)
        Movement.teleport_unit(uid, { 0, 1, 0 })
        assert.are.equal(17, State.units[uid].health)
    end)

    it("E9. Amblis Transposition swaps onto the piece: the arriving unit ticks, the leaving one does not", function()
        hazard()
        local seen = spy_moves()
        local caster = unit("C", "player1", { -8, 1, -5 })
        unit("a", "player1", { -3, 1, 0 })
        unit("b", "player2", { 0, 1, 0 })
        local prompts = {}
        State._decision_auto_resolver = function(d)
            table.insert(prompts, d.type)
            return nil
        end
        unit("ow", "player2", { 0, 1, 5 }, {
            skills = { { name = "Overwatch", level = 2 } },
            stats = { acc = 0, pow = "4/2", rng = 8, spd = 4, def = 3, hp = 10 },
        })
        open_activation(caster)
        give_spell("player1", "Amblis Transposition", 10)
        Spells.play_spell("player1", "Amblis Transposition", { "a", "b" })
        assert.is_near(0, px("a"), TOL)
        assert.is_near(-3, px("b"), TOL)
        assert.are.equal(17, State.units.a.health, "a arrived on the piece")
        assert.are.equal(20, State.units.b.health, "b left it")
        local pa, pb = last_for(seen, "a"), last_for(seen, "b")
        assert.is_not_nil(pa, "a's swap emitted")
        assert.is_not_nil(pb, "b's swap emitted")
        assert.are.equal("swap", pa.force_type)
        assert.is_true(pa.forced == true)
        assert.are.equal("none", pa.traversal)
        assert.is_near(-3, pa.origin[1] or pa.origin.x, TOL)
        assert.is_near(0, pb.origin[1] or pb.origin.x, TOL)
        assert.are.equal(0, count_lines(prompts, "overwatch"), "Overwatch does not wake on a swap")
    end)

    it("E10. Swap Spellbound swaps onto the piece: the arriving caster ticks, the ally does not", function()
        hazard()
        local seen = spy_moves()
        local uid = unit("nariev", "player1", { -3, 1, 0 }, { skills = { { name = "Swap Spellbound", level = 1 } } })
        unit("sb", "player1", { 0, 1, 0 }, { card_name = "Arcane Sentinel" })
        open_activation(uid)
        local result
        APSkills.use_skill(uid, "Swap Spellbound", { "sb" }, function(r)
            result = r
        end)
        assert.is_true(result and result.valid or false, tostring(result and result.reason))
        assert.is_near(0, px("nariev"), TOL)
        assert.is_near(-3, px("sb"), TOL)
        assert.are.equal(17, State.units.nariev.health)
        assert.are.equal(20, State.units.sb.health)
        local pn, ps = last_for(seen, "nariev"), last_for(seen, "sb")
        assert.are.equal("swap", pn.force_type)
        assert.are.equal("swap", ps.force_type)
        assert.are.equal("none", pn.traversal)
    end)

    it("E11. Trapjaw Chain does not fire on a swap (it wants a pull)", function()
        local seen = spy_moves()
        local uid = unit("nariev", "player1", { -3, 1, 0 }, { skills = { { name = "Swap Spellbound", level = 1 } } })
        unit("sb", "player1", { 2, 1, 0 }, { card_name = "Arcane Sentinel" })
        local bearer = unit("bearer", "player2", { 3.6, 1, 0 }) -- rim 0.1" from sb's spot: engaged, not stacked
        EffectRegistry.equip_attachment(bearer, "Trapjaw Chain")
        open_activation(uid)
        APSkills.use_skill(uid, "Swap Spellbound", { "sb" }, function() end)
        assert.is_near(2, px("nariev"), TOL)
        assert.is_true(Engagement.is_engaged_with("nariev", bearer), "fixture: the swap ends engaged with the bearer")
        assert.are.equal(20, State.units.nariev.health, "no Trapjaw damage on a swap")
        assert.is_not_nil(last_for(seen, "nariev"))
    end)
end)

-- =========================================================================
-- F. Fences
-- =========================================================================

describe("S63 CA-22 F: source fences", function()
    -- every module in the build, in order (review lens C: a fence over a
    -- hand-picked list could not see a new emitter elsewhere)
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

    it("F1. every production on_move_resolved emitter passes origin and traversal (exactly ten sites)", function()
        local sites = 0
        for _, rel in ipairs(build_files()) do
            local src = strip_comments(read_source(rel))
            local lines = {}
            for line in (src .. "\n"):gmatch("(.-)\n") do
                table.insert(lines, line)
            end
            for i, line in ipairs(lines) do
                if line:find('Events.fire("on_move_resolved"', 1, true) then
                    sites = sites + 1
                    -- the payload is either the inline table that follows the
                    -- fire, or a named local defined above it INSIDE the same
                    -- function (the walk stops at the enclosing function line,
                    -- so a sibling function's payload cannot stand in)
                    local text
                    local name = line:match('Events%.fire%("on_move_resolved",%s*([%w_]+)%s*%)')
                    if name then
                        for j = i - 1, 1, -1 do
                            -- a MODULE-LEVEL function line (column 0) ends the
                            -- walk; the nested tail closures between a payload
                            -- and its fire are indented
                            if lines[j]:find("^local%s+function") or lines[j]:find("^function") then
                                break
                            end
                            -- `local p = {` or a later assignment `p = {` (the charge
                            -- declares move_payload first and fills it under `if dest`)
                            if
                                lines[j]:find("local%s+" .. name .. "%s*=%s*{%s*$")
                                or lines[j]:find("^%s*" .. name .. "%s*=%s*{%s*$")
                            then
                                local block = {}
                                for k = j, math.min(#lines, j + 14) do
                                    table.insert(block, lines[k])
                                    if lines[k]:find("^%s*}") and k > j then
                                        break
                                    end
                                end
                                text = table.concat(block, "\n")
                                break
                            end
                        end
                        assert.truthy(text, rel .. ":" .. i .. " payload " .. name .. " not found in this function")
                    else
                        assert.truthy(line:find("{%s*$"), rel .. ":" .. i .. " payload is neither a local nor inline")
                        local block = {}
                        for k = i, math.min(#lines, i + 14) do
                            table.insert(block, lines[k])
                            if lines[k]:find("^%s*}%)") then
                                break
                            end
                        end
                        text = table.concat(block, "\n")
                    end
                    assert.truthy(text:find("[^%w_]origin%s*=", 1), rel .. ":" .. i .. " carries no origin")
                    assert.truthy(text:find("[^%w_]traversal%s*=", 1), rel .. ":" .. i .. " carries no traversal")
                end
            end
        end
        -- the eight pre-S63 sites (move, charge, shift, two granted doors, Trample
        -- Through, the forced commit, teleport), the ONE shared swap emitter
        -- (Movement.fire_swap_moves) and Rush of Salvation's run.
        -- S76 AMENDED 10 -> 11: Overrun (effects/skills.lua, the `overrun`
        -- resolver -- delegated ruling OV-a: Overrun IS a move) fires its own
        -- non-forced on_move_resolved; its inline `payload` local carries
        -- an `origin` and a `traversal` field, and that PRESENCE is all the
        -- per-site asserts above check (a text scan cannot tell that `origin`
        -- is the pre-move copy -- S76 F2 corrected this comment, which said
        -- it did). The VALUE is pinned behaviourally by spec/s76_f2_spec.lua
        -- W5: a walker's Overrun across Hazardous terrain ticks, which it can
        -- only do when `origin` is the pre-move position. The fence's intent
        -- is unchanged: a NEW emitter must be counted here on purpose, with
        -- both fields.
        assert.are.equal(11, sites, "every production emitter is accounted for")
    end)

    it(
        "F1b. every production position writer outside Bridge.move_unit sits in a function that fires the event",
        function()
            -- review lens A: a writer that fires nothing is invisible to F1
            local writers = {}
            for _, rel in ipairs(build_files()) do
                local src = strip_comments(read_source(rel))
                local lines = {}
                for line in (src .. "\n"):gmatch("(.-)\n") do
                    table.insert(lines, line)
                end
                for i, line in ipairs(lines) do
                    if
                        (line:find("%.position%s*=%s*[%w_{]") or line:find('%["position"%]%s*=%s*[%w_{]'))
                        and not line:find("==")
                    then
                        -- the enclosing function's text
                        local start = i
                        while
                            start > 1
                            and not (lines[start]:find("^%s*local%s+function") or lines[start]:find("^%s*function"))
                        do
                            start = start - 1
                        end
                        local stop = i
                        while stop < #lines and not lines[stop]:find("^end%s*$") do
                            stop = stop + 1
                        end
                        local body = table.concat(lines, "\n", start, stop)
                        if
                            not body:find('Events.fire("on_move_resolved"', 1, true)
                            and not body:find("Movement.fire_swap_moves(", 1, true)
                        then
                            table.insert(writers, rel .. ":" .. i .. " " .. line:gsub("^%s+", ""))
                        end
                    end
                end
            end
            -- the writers that are NOT moves: deploys, placement, setup, snapshots,
            -- the undo rewind, the defeat teardown, the summons, the test seeds
            local allowed = {
                "lua/bridge.lua",
                "lua/state.lua",
                "lua/setup.lua",
                "lua/setup_compat.lua",
                "lua/placement.lua",
                "lua/endgame.lua",
                "lua/ui.lua",
                "lua/hud_compat.lua",
                "lua/debug_spawn.lua",
                "lua/debug_overlay.lua",
                "lua/main.lua",
                "lua/mod_integrity.lua",
                "lua/agent_view.lua", -- S155: the agent view's trial-point probes (pcall'd, position restored, no move)
                -- S244: the lesson's H.with_position trial-point probe (pcall'd,
                -- position restored in the same call, no move)
                "lua/lessons/ch4_charge.lua",
            }
            local unexpected = {}
            for _, w in ipairs(writers) do
                local ok = false
                for _, a in ipairs(allowed) do
                    if w:sub(1, #a + 1) == a .. ":" then
                        ok = true
                    end
                end
                -- a writer in an effects module that is NOT a move is exempted
                -- here BY NAME once it has been read and judged (verifier:
                -- the first cut was a substring wildcard that exempted nothing
                -- today and anything tomorrow); none existed until S78
                local exempt_by_name = {
                    -- S78 (P3): Landshift places a HUSK (State.husks), not a
                    -- unit -- no unit moved, so no on_move_resolved is owed.
                    " husk.position = { dx, hy, dz }",
                }
                for _, name in ipairs(exempt_by_name) do
                    if w:find(name, 1, true) then
                        ok = true
                    end
                end
                if not ok then
                    table.insert(unexpected, w)
                end
            end
            assert.are.same({}, unexpected)
        end
    )

    it("F2. the Hazardous move handler reads Terrain.base_path_enters_terrain", function()
        local src = strip_comments(read_source("lua/terrain.lua"))
        local body = src:match("function Terrain%._register_hazardous(.-)\nend\n")
        assert.truthy(body)
        assert.truthy(body:find("Terrain.base_path_enters_terrain", 1, true))
        assert.truthy(body:find('"base"', 1, true), "the handler keys on traversal base")
    end)
end)
