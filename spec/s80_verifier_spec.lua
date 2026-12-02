-- S80 / CA-15, the INDEPENDENT VERIFIER's spec: the defects it found (V1 the
-- stale path walk, V2 Hazardous on -> off -> on) and the cover gaps its
-- mutation run measured in the S80 code.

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
local PRISTINE_NODE_CAP = Movement.PATH_NODE_CAP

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
    _G.printToAll = function() end
end)

after_each(function()
    Combat._die_override = nil
    Combat._die_override_persist = false
    Movement.PATH_NODE_CAP = PRISTINE_NODE_CAP
    _tts_mock.restore()
end)

local SPD5 = "Armored Revenant" -- SPD 5
local SPD8 = "Warden's Lancer" -- SPD 8
local BLOCKER = "Knight of Astaris" -- SPD 5
local RAIDER = "Boneclaw Raider" -- SPD 6, a walker

local function card_unit(id, owner, card_name, pos, radius, extra_skills)
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
    end
    for _, s in ipairs(extra_skills or {}) do
        table.insert(skills, s)
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = card_name,
        position = pos,
        guid = "standee_" .. id,
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        base_radius = radius or 0.5,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

local function rect(guid, card_name, x0, z0, x1, z1, kind, skills)
    local poly = { { x0, z0 }, { x1, z0 }, { x1, z1 }, { x0, z1 } }
    local fp = Geometry.make_footprint({ poly }, { (x0 + x1) / 2, (z0 + z1) / 2 }, 0)
    Terrain.register_terrain({
        guid = guid,
        card_name = card_name,
        position = { (x0 + x1) / 2, 0, (z0 + z1) / 2 },
        footprint = fp,
        regions = kind and { { kind = kind, polygon = poly } } or {},
        skills = skills or {},
    })
    return State.terrain_pieces[#State.terrain_pieces]
end

local function hazard(guid, x0, z0, x1, z1)
    return rect(guid, "Hot Ground " .. guid, x0, z0, x1, z1, nil, { { name = "Hazardous", level = 3 } })
end

local function has(s, needle)
    return string.find(s or "", needle, 1, true) ~= nil
end

local function moves_seen()
    local seen = {}
    Events.on("on_move_resolved", function(data)
        table.insert(seen, data)
    end, { source_id = "s80v_spy", priority = 4 })
    return seen
end

local function activate(uid)
    State.active_player = State.units[uid].owner
    local res = Actions.begin_activation(uid)
    assert.is_true(res and res.valid or false, "fixture: activation of " .. uid)
end

-- =========================================================================
-- V1. A path walk is superseded by a newer move of the same standee, and by
-- the engine putting the unit somewhere else (Undo, push, defeat).
-- =========================================================================

describe("S80 verifier V1: a stale path walk stops", function()
    -- S97: a 3+ point walk is a Wait.time-driven glide of setPosition writes
    -- (op "pos") after a start pause; a sync to the engine's position is one
    -- setPositionSmooth (op "smooth"). Wait.time is DEFERRED here so a spec
    -- can act between the walk's start and its later writes.
    local calls
    local function recorder()
        calls = {}
        _tts_mock.wait_time_defer(true)
        local objs = {}
        _G.getObjectFromGUID = function(guid)
            if not objs[guid] then
                local o = _tts_mock.make_object({ guid = guid })
                o.setPositionSmooth = function(p)
                    table.insert(calls, { op = "smooth", guid = guid, x = p.x or p[1], z = p.z or p[3] })
                end
                o.setPosition = function(p)
                    table.insert(calls, { op = "pos", guid = guid, x = p.x or p[1], z = p.z or p[3] })
                end
                o.isDestroyed = function()
                    return false
                end
                objs[guid] = o
            end
            return objs[guid]
        end
    end
    local PATH = { { 0, 1, 0 }, { 1, 1, 2 }, { 3, 1, 2 }, { 4, 1, 0 } }

    local function land_all()
        for _ = 1, 500 do
            if _tts_mock.wait_time_pending() == 0 then
                return
            end
            _tts_mock.wait_time_step()
        end
        error("the walk never finished")
    end

    it("V1a. the baseline: an undisturbed walk glides from the origin and ends at the destination", function()
        recorder()
        State.add_test_unit({ unit_id = "u", guid = "g", position = { 4, 1, 0 } })
        Bridge.move_standee_along("g", { 4, 1, 0 }, PATH)
        land_all()
        assert.is_true(#calls > 3)
        assert.are.equal(0, calls[1].x)
        assert.are.equal("pos", calls[#calls].op)
        assert.are.equal(4, calls[#calls].x)
        assert.are.equal(0, calls[#calls].z)
    end)

    it("V1b. a second move of the same standee QUEUES (S97): no stale point after the first walk's end", function()
        recorder()
        State.add_test_unit({ unit_id = "u", guid = "g", position = { 4, 1, 0 } })
        Bridge.move_standee_along("g", { 4, 1, 0 }, PATH)
        _tts_mock.wait_time_step() -- the pause
        _tts_mock.wait_time_step() -- one glide tick
        -- a new move on from (4, 0), written by the engine FIRST exactly as
        -- every emitter does, then animated
        State.units.u.position = { 7, 1, 0 }
        Bridge.move_standee_along("g", { 7, 1, 0 }, { { 4, 1, 0 }, { 5, 1, 1 }, { 7, 1, 0 } })
        land_all()
        assert.are.equal(7, calls[#calls].x, "the standee ends where the engine has the unit")
        local ended = nil
        for i, c in ipairs(calls) do
            if c.x == 4 and c.z == 0 then
                ended = i
                break
            end
        end
        assert.is_truthy(ended, "the first walk reached its own end")
        for i = ended + 1, #calls do
            assert.is_true(calls[i].x >= 4 - 1e-9, "no stale point of the first walk after it ended")
        end
    end)

    it("V1b2. a straight move of the same standee (a 2-point path) waits for the walk, then runs", function()
        recorder()
        State.add_test_unit({ unit_id = "u", guid = "g", position = { 4, 1, 0 } })
        Bridge.move_standee_along("g", { 4, 1, 0 }, PATH)
        -- a later move ends back on the SAME point
        Bridge.move_standee_along("g", { 4, 1, 0 }, nil)
        land_all()
        -- S98: a straight move glides too; this one has no length, so it is the
        -- final write on the point, after the walk reached that end.
        assert.are.equal("pos", calls[#calls].op, "the straight move comes last")
        assert.are.equal(4, calls[#calls].x)
        assert.are.equal(4, calls[#calls - 1].x, "after the walk reached its end")
        assert.are.equal("pos", calls[#calls - 1].op)
        for _, c in ipairs(calls) do
            assert.are_not.equal("smooth", c.op)
        end
    end)

    it("V1c. Undo mid-walk: the walk stops, the standee stays where Undo put it", function()
        recorder()
        State.add_test_unit({ unit_id = "u", guid = "g", position = { 4, 1, 0 } })
        Bridge.move_standee_along("g", { 4, 1, 0 }, PATH)
        _tts_mock.wait_time_step()
        local before = #calls
        State.units.u.position = { 0, 1, 0 } -- what pop_undo writes
        land_all()
        assert.are.equal(before + 1, #calls, "no glide write after the engine moved the unit elsewhere")
        assert.are.equal("smooth", calls[#calls].op, "one sync to where the engine has the unit, then stop")
        assert.are.equal(0, calls[#calls].x)
        assert.are.equal(0, calls[#calls].z)
    end)

    it("V1c2. a position written WITHOUT a standee move still ends with the standee on it", function()
        recorder()
        State.add_test_unit({ unit_id = "u", guid = "g", position = { 4, 1, 0 } })
        Bridge.move_standee_along("g", { 4, 1, 0 }, PATH)
        State.units.u.position = { 5, 1, -1 }
        land_all()
        assert.are.equal(5, calls[#calls].x)
        assert.are.equal(-1, calls[#calls].z)
        assert.are.equal(2, #calls)
    end)

    it("V1d. the unit is gone from the engine (defeated mid-walk): the walk stops", function()
        recorder()
        State.add_test_unit({ unit_id = "u", guid = "g", position = { 4, 1, 0 } })
        Bridge.move_standee_along("g", { 4, 1, 0 }, PATH)
        State.units.u = nil
        land_all()
        assert.are.equal(1, #calls)
    end)

    it("V1e. Actions.undo_last_action during a curved move leaves the standee at the origin", function()
        recorder()
        card_unit("A", "player1", SPD5, { 0, 1, 0 })
        card_unit("B", "player2", BLOCKER, { 2, 1, 0 })
        activate("A")
        local v = Movement.validate_move("A", { 4, 1, 0 })
        assert.is_true(v.valid and #v.path >= 3, "fixture: a curved move")
        State.push_undo("A") -- as Phases._action_move does
        Bridge.move_unit("A", { 4, 1, 0 }, v.path)
        local before = #calls
        assert.is_true(before >= 1)
        local r = Actions.undo_last_action()
        assert.is_true(r.valid, tostring(r.reason))
        land_all()
        local last = nil
        for _, c in ipairs(calls) do
            if c.guid == "standee_A" then
                last = c
            end
        end
        assert.is_near(0, last.x, 1e-6, "the last smooth move is Undo's, to the origin")
        assert.is_near(0, last.z, 1e-6)
    end)
end)

-- =========================================================================
-- V2. Hazardous: a curve that starts on the piece, leaves it and lands back
-- on it entered it on the way back.
-- =========================================================================

describe("S80 verifier V2: on -> off -> on along a curve ticks Hazardous", function()
    local O, D = { 0, 1, 0 }, { 4, 1, 0 }
    local function fire(uid, path)
        State.units[uid].position = { D[1], D[2], D[3] }
        Events.fire("on_move_resolved", {
            unit_id = uid,
            origin = O,
            destination = D,
            traversal = "base",
            path = path,
        })
    end

    it("V2a. leaving the piece and coming back onto it ticks", function()
        hazard("h", -1, -1, 5, 1)
        card_unit("A", "player1", SPD8, O)
        local hp = State.units.A.health
        fire("A", { { 0, 1, 0 }, { 0, 1, -2.5 }, { 4, 1, -2.5 }, { 4, 1, 0 } })
        assert.are.equal(hp - 3, State.units.A.health)
    end)

    it("V2b. a curve that stays on the piece throughout does not tick", function()
        hazard("h", -1, -1, 5, 1)
        card_unit("A", "player1", SPD8, O)
        local hp = State.units.A.health
        fire("A", { { 0, 1, 0 }, { 2, 1, 0.3 }, { 4, 1, 0 } })
        assert.are.equal(hp, State.units.A.health)
    end)

    it("V2c. the chord from on the piece to on the piece does not tick (S63 unchanged)", function()
        hazard("h", -1, -1, 5, 1)
        card_unit("A", "player1", SPD8, O)
        local hp = State.units.A.health
        fire("A", { { 0, 1, 0 }, { 4, 1, 0 } })
        assert.are.equal(hp, State.units.A.health)
    end)

    it("V2d. a hop (traversal none) along the same off-and-back path does not tick", function()
        hazard("h", -1, -1, 5, 1)
        card_unit("A", "player1", SPD8, O)
        local hp = State.units.A.health
        State.units.A.position = { D[1], D[2], D[3] }
        Events.fire("on_move_resolved", {
            unit_id = "A",
            origin = O,
            destination = D,
            traversal = "none",
            path = { { 0, 1, 0 }, { 0, 1, -2.5 }, { 4, 1, -2.5 }, { 4, 1, 0 } },
        })
        assert.are.equal(hp, State.units.A.health)
    end)

    -- HZ-b (S80, owner's delegated ruling): a straight sweep that starts on
    -- one blob of a multi-polygon piece, crosses another and lands back on
    -- the first entered the blob it crossed.
    local function two_blob_hazard()
        local U = { { -1, 1 }, { -1, -3 }, { 5, -3 }, { 5, 1 }, { 3, 1 }, { 3, -1.5 }, { 1, -1.5 }, { 1, 1 } }
        local Y = { { 1.5, -1 }, { 2.5, -1 }, { 2.5, 1 }, { 1.5, 1 } }
        Terrain.register_terrain({
            guid = "hb",
            card_name = "Hot Ground hb",
            position = { 2, 0, -1 },
            footprint = Geometry.make_footprint({ U, Y }, { 2, -1 }, 0),
            regions = {},
            skills = { { name = "Hazardous", level = 3 } },
        })
    end

    it("HZb1. a chord payload across the second blob ticks", function()
        two_blob_hazard()
        card_unit("A", "player1", SPD8, O)
        local hp = State.units.A.health
        fire("A", { { 0, 1, 0 }, { 4, 1, 0 } })
        assert.are.equal(hp - 3, State.units.A.health)
    end)

    it("HZb2. a bare swept payload (origin, no path) across the second blob ticks", function()
        two_blob_hazard()
        card_unit("A", "player1", SPD8, O)
        local hp = State.units.A.health
        fire("A", nil)
        assert.are.equal(hp - 3, State.units.A.health)
    end)

    it("HZb3. control: the same chord on a one-blob U (nothing crossed) does not tick", function()
        local U = { { -1, 1 }, { -1, -3 }, { 5, -3 }, { 5, 1 }, { 3, 1 }, { 3, -1.5 }, { 1, -1.5 }, { 1, 1 } }
        Terrain.register_terrain({
            guid = "hu",
            card_name = "Hot Ground hu",
            position = { 2, 0, -1 },
            footprint = Geometry.make_footprint({ U }, { 2, -1 }, 0),
            regions = {},
            skills = { { name = "Hazardous", level = 3 } },
        })
        card_unit("A", "player1", SPD8, O)
        local hp = State.units.A.health
        fire("A", { { 0, 1, 0 }, { 4, 1, 0 } })
        assert.are.equal(hp, State.units.A.health)
    end)
end)

-- =========================================================================
-- G. Cover gaps the verifier's mutation run measured (each example names the
-- mutation that left the suite green before it existed).
-- =========================================================================

local ORIGIN = { 0, 1, 0 }
local DEST = { 4, 1, 0 }

local function model_fixture()
    card_unit("A", "player1", SPD8, ORIGIN)
    card_unit("B", "player2", BLOCKER, { 2, 1, 0 })
end

local function poly_region(guid, poly)
    local cx, cz = 0, 0
    for _, p in ipairs(poly) do
        cx, cz = cx + p[1] / #poly, cz + p[2] / #poly
    end
    local fp = Geometry.make_footprint({ poly }, { cx, cz }, 0)
    Terrain.register_terrain({
        guid = guid,
        card_name = "Wall " .. guid,
        position = { cx, 0, cz },
        footprint = fp,
        regions = { { kind = "tall", polygon = poly } },
        skills = {},
    })
end

-- The HZ fixture of s80_f1_spec: the tight route round B runs north, through
-- the hazard's rim; a clean southern route fits SPD 8.
local function hazard_fixture(card)
    card_unit("A", "player1", card, ORIGIN)
    card_unit("B", "player1", SPD5, { 2, 1, -0.3 })
    return hazard("north", 1.6, 1.2, 2.4, 1.8)
end

local function recorder()
    -- S97: `calls` the setPositionSmooth moves, `glide` the setPosition
    -- writes of a 3+ point route's glide.
    local rec = { calls = {}, glide = {}, moving = false, destroyed = false }
    local objs = {}
    _G.getObjectFromGUID = function(guid)
        if not objs[guid] then
            local o = _tts_mock.make_object({ guid = guid })
            o.setPositionSmooth = function(p)
                table.insert(rec.calls, { guid = guid, x = p.x or p[1], z = p.z or p[3] })
            end
            o.setPosition = function(p)
                table.insert(rec.glide, { guid = guid, x = p.x or p[1], z = p.z or p[3] })
            end
            o.isSmoothMoving = function()
                return rec.moving
            end
            o.isDestroyed = function()
                return rec.destroyed
            end
            objs[guid] = o
        end
        return objs[guid]
    end
    function rec.of(guid)
        local out = {}
        for _, c in ipairs(rec.calls) do
            if c.guid == guid then
                table.insert(out, c)
            end
        end
        return out
    end
    return rec
end

describe("S80 verifier G: validate_move / find_move_path cover", function()
    it("G1 (VM-onmodel-r0). a landing whose RIM overlaps a model keeps the chord's reason, unsearched", function()
        card_unit("A", "player1", SPD8, ORIGIN)
        card_unit("B", "player2", BLOCKER, { 4, 1, 0 })
        -- centres 0.7 apart, bases 0.5 + 0.5: the rim overlaps, the centre does not
        local sentinel = { expansions = 0, cap_hit = false, passes = 0, sentinel = true }
        Movement._last_path_stats = sentinel
        local r = Movement.validate_move("A", { 3.3, 1, 0 })
        assert.is_false(r.valid)
        assert.are.equal("path blocked by B", r.reason)
        assert.are.equal(sentinel, Movement._last_path_stats, "no search was run")
    end)

    it("G2 (NB-4conn). a 45-degree corridor too narrow for an orthogonal lattice step is followed", function()
        -- A V-shaped corridor 1.3 inch wide (0.15 clearance a side for a 1 inch
        -- base) along z = x to the apex (3, 3), then down to (6, 0). Off the
        -- corridor's centre line by one ORTHOGONAL step (0.354 inch) the base
        -- clips a wall, so only diagonal lattice moves stay admissible.
        local o = 0.65 * math.sqrt(2)
        poly_region("low", { { -1, -1 - o }, { 3, 3 - o }, { 7, -1 - o }, { 7, -6 }, { -1, -6 } })
        poly_region("upl", { { -1, -1 + o }, { 3, 3 + o }, { 3, 7 }, { -1, 7 } })
        poly_region("upr", { { 3, 3 + o }, { 7, -1 + o }, { 7, 7 }, { 3, 7 } })
        card_unit("A", "player1", SPD8, ORIGIN)
        local dest = { 6, 1, 0 }
        local r = Movement.validate_move("A", dest, { max_inches = 9 })
        assert.is_true(r.valid, tostring(r.reason))
        -- along the corridor, cutting the inner apex: under the 6 sqrt 2 = 8.485
        -- centre line (measured 8.22)
        assert.is_true(r.path_inches < 6 * math.sqrt(2), tostring(r.path_inches))
    end)

    it("G4 (TS-latstat-wrong). lattice_inches is the raw lattice route, longer than the witness", function()
        model_fixture()
        local r = Movement.validate_move("A", DEST)
        assert.is_true(r.valid)
        local lat = Movement._last_path_stats.lattice_inches
        assert.is_number(lat)
        assert.is_true(lat > r.path_inches + 0.01, "lattice " .. lat .. " vs witness " .. r.path_inches)
    end)

    it("G5 (FM-accept-tight). a witness 0.02 inch under its bound is accepted", function()
        model_fixture()
        local len = Movement.validate_move("A", DEST).path_inches
        local r = Movement.validate_move("A", DEST, { max_inches = len + 0.02 })
        assert.is_true(r.valid, tostring(r.reason))
        assert.is_true(r.path_inches <= len + 0.02 + 0.001)
    end)

    it("G6 (FM-grid-opt-ignored). opts.grid_inches is the lattice pitch", function()
        model_fixture()
        assert.is_table(Movement.find_move_path("A", DEST))
        local default = Movement._last_path_stats.expansions
        assert.is_table(Movement.find_move_path("A", DEST, { grid_inches = 0.25 }))
        local fine = Movement._last_path_stats.expansions
        assert.is_true(fine > default, "0.25 inch pitch " .. fine .. " vs default " .. default)
    end)

    it("G7 (FM-cap-opt-ignored). opts.node_cap caps the pass", function()
        model_fixture()
        local found, why = Movement.find_move_path("A", DEST, { node_cap = 3 })
        assert.is_nil(found)
        assert.are.equal("node cap", why)
        assert.is_true(Movement._last_path_stats.cap_hit)
    end)

    it("PF-a. the expansion budget spans both passes, and the default stays near a 1 s stall", function()
        -- Only the hazard route fits SPD 5 (s80_f1 HZ2), so both passes run.
        hazard_fixture(SPD5)
        hazard("south", 1.6, -2.1, 2.4, -1.5)
        assert.is_table(Movement.find_move_path("A", DEST))
        local st = Movement._last_path_stats
        assert.are.equal(2, st.passes, "fixture: the clean pass failed, the plain one answered")
        local total = st.expansions
        -- one short of the two passes together: each pass alone fits, the sum does not
        local found, why = Movement.find_move_path("A", DEST, { node_cap = total - 1 })
        assert.is_nil(found, "a per-pass budget would have answered with " .. total .. " expansions")
        assert.are.equal("node cap", why)
        -- 50 ms + 1.5 ms an expansion measured live under MoonSharp
        assert.is_true(Movement.PATH_NODE_CAP <= 600, "default cap " .. Movement.PATH_NODE_CAP)
        assert.is_true(Movement.PATH_NODE_CAP >= 300, "headroom over the largest legal fixture (85)")
    end)

    it("G8/G9 (FM-hzfree-flag, FM-passes-1, FM-passes-inc). hazard_free and the pass count", function()
        hazard_fixture(SPD8)
        local clean = Movement.find_move_path("A", DEST)
        assert.is_table(clean)
        assert.is_true(clean.hazard_free)
        assert.are.equal(1, Movement._last_path_stats.passes, "the hazard-free pass answered")
        local plain = Movement.find_move_path("A", DEST, { avoid_hazards = false })
        assert.is_table(plain)
        assert.is_nil(plain.hazard_free)
        assert.are.equal(1, Movement._last_path_stats.passes, "one unrestricted pass")
        reset_all()
        hazard_fixture(SPD5)
        hazard("south", 1.6, -2.1, 2.4, -1.5)
        local forced = Movement.find_move_path("A", DEST)
        assert.is_table(forced)
        assert.is_nil(forced.hazard_free)
        assert.are.equal(2, Movement._last_path_stats.passes, "the clean pass failed, the fallback answered")
    end)
end)

describe("S80 verifier G: the granted executor", function()
    local function grant(cap)
        card_unit("G", "player1", SPD5, { 10, 1, 10 })
        card_unit("M", "player1", SPD5, ORIGIN)
        activate("G")
        table.insert(
            State.current_activation.granted_actions,
            { unit_id = "M", action = "move", ap_budget = 2, max_inches = cap }
        )
    end

    it("G10 (AC-egm-bare). a cap ABOVE SPD does not widen execute_granted_move's reach", function()
        grant(9)
        local r
        Actions.execute_granted_move("M", { 6.5, 1, 0 }, function(x)
            r = x
        end)
        assert.is_false(r.valid, "6.5 inch chord on an SPD 5 unit with a 9 inch cap")
        assert.are.same({ 0, 1, 0 }, State.units.M.position)
    end)

    it(
        "G11 (AC-egm-standee-forcepath). a free-hit push interrupts: the standee goes straight to the push spot",
        function()
            local rec = recorder()
            grant(nil)
            card_unit("B", "player2", BLOCKER, { 2, 1, 0 })
            local saved_check, saved_ret = Engagement.check_retaliation, Combat.resolve_retaliation
            Engagement.check_retaliation = function()
                return { retaliators = { "B" } }
            end
            Combat.resolve_retaliation = function(_ret, uid, cb)
                State.units[uid].position = { 0, 1, -1.5 }
                cb()
            end
            local ok, err = pcall(function()
                local v = Movement.validate_move("M", DEST)
                assert.is_true(v.valid and #v.path >= 3, "fixture: the planned move is a curve")
                local r
                Actions.execute_granted_move("M", DEST, function(x)
                    r = x
                end)
                assert.is_true(r and r.valid or false)
            end)
            Engagement.check_retaliation, Combat.resolve_retaliation = saved_check, saved_ret
            assert.is_true(ok, tostring(err))
            -- S98: the straight move to the push spot GLIDES (on the chord from
            -- where the standee stands) -- still no walk along the stale route
            assert.are.equal(0, #rec.of("standee_M"), "no smooth move")
            local got = {}
            for _, c in ipairs(rec.glide) do
                if c.guid == "standee_M" then
                    table.insert(got, c)
                end
            end
            assert.is_true(#got > 1, "a glide")
            for _, c in ipairs(got) do
                assert.is_true(math.abs(c.x) < 1e-6 and c.z <= 1e-6 and c.z >= -1.5 - 1e-6, "on the straight line")
            end
            assert.are.equal(0, got[#got].x)
            assert.are.equal(-1.5, got[#got].z)
        end
    )
end)

describe("S80 verifier G: Bridge.move_standee_along", function()
    it("G12 (BR-n<=3). a 3-point path glides past its one waypoint to the destination", function()
        local rec = recorder()
        State.add_test_unit({ unit_id = "u", guid = "g", position = { 4, 1, 0 } })
        Bridge.move_standee_along("g", { 4, 1, 0 }, { { 0, 1, 0 }, { 2, 1, 2 }, { 4, 1, 0 } })
        assert.are.equal(0, #rec.calls, "no eased leg")
        local g = rec.glide
        assert.are.equal(0, g[1].x)
        assert.are.equal(4, g[#g].x)
        assert.are.equal(0, g[#g].z)
        local up, down = false, false
        for _, p in ipairs(g) do
            if p.x > 1e-9 and p.x < 2 - 1e-9 then
                up = up or math.abs(p.z - p.x) < 1e-6
            elseif p.x > 2 + 1e-9 and p.x < 4 - 1e-9 then
                down = down or math.abs(p.z - (4 - p.x)) < 1e-6
            end
            assert.is_true(p.z >= -1e-9 and p.z <= 2 + 1e-9, "on the route, never off it")
        end
        assert.is_true(up and down, "the glide runs along both legs")
    end)

    it("G13 (BR-timeout-nil). a standee TTS reports as moving forever does not stall the glide", function()
        local rec = recorder()
        rec.moving = true
        State.add_test_unit({ unit_id = "u", guid = "g", position = { 4, 1, 0 } })
        Bridge.move_standee_along("g", { 4, 1, 0 }, { { 0, 1, 0 }, { 1, 1, 2 }, { 3, 1, 2 }, { 4, 1, 0 } })
        assert.are.equal(4, rec.glide[#rec.glide].x)
        assert.are.equal(0, rec.glide[#rec.glide].z)
    end)

    it("G14 (BR-destroyed-off). a standee destroyed mid-walk is not driven again", function()
        local rec = recorder()
        _tts_mock.wait_time_defer(true)
        State.add_test_unit({ unit_id = "u", guid = "g", position = { 4, 1, 0 } })
        Bridge.move_standee_along("g", { 4, 1, 0 }, { { 0, 1, 0 }, { 1, 1, 2 }, { 3, 1, 2 }, { 4, 1, 0 } })
        _tts_mock.wait_time_step()
        local before = #rec.glide
        rec.destroyed = true
        for _ = 1, 10 do
            _tts_mock.wait_time_step()
        end
        assert.are.equal(before, #rec.glide)
        assert.are.equal(0, #rec.calls)
        assert.are.equal(0, _tts_mock.wait_time_pending(), "the glide stopped scheduling")
    end)
end)

describe("S80 verifier G: Terrain._payload_path", function()
    it("G15 (TR-pp-len1). a one-point path is not a path", function()
        assert.is_nil(Terrain._payload_path({ origin = { 0, 1, 0 }, path = { { 0, 1, 0 } } }))
        assert.is_nil(
            Terrain._payload_path({ origin = { 0, 1, 0 }, destination = { 0, 1, 0 }, path = { { 0, 1, 0 } } })
        )
    end)
end)

describe("S80 verifier G: witness quality", function()
    it("Q1 (RF-fracs-1). the refinement's finer fractions: measured witnesses pinned at +0.012 inch", function()
        -- Measured on this tree: round a model 4.548 (true shortest 4.511),
        -- round the 1 inch tall rock 6.549 (true 6.395). With only the
        -- half-pitch refinement step they read 4.606 / 6.708 -- inside the m3
        -- 5% slack, so s80_f1_spec OP1/OP2 cannot see the loss.
        model_fixture()
        local r = Movement.validate_move("A", DEST)
        assert.is_true(r.valid and r.path_inches <= 4.56, tostring(r.path_inches))
        reset_all()
        card_unit("A", "player1", SPD8, ORIGIN)
        rect("rock", "Tall Rock", 2.5, -0.5, 3.5, 0.5, "tall")
        r = Movement.validate_move("A", { 6, 1, 0 })
        assert.is_true(r.valid and r.path_inches <= 6.56, tostring(r.path_inches))
    end)
end)

describe("S80 verifier G: Overrun along a curve", function()
    local function use(uid, targets)
        local res
        APSkills.use_skill(uid, "Overrun", targets, function(r)
            res = r
        end)
        assert.is_truthy(res, "the skill terminal ran")
        return res
    end

    local function walker()
        card_unit("wk", "player1", RAIDER, { 0, 1, 0 }, 0.5, { { name = "Overrun", level = 2 } })
        activate("wk")
    end

    it("OVG1 (OV-chord-loe-off). a tall wall refuses with the LoE reason as the prefix", function()
        walker()
        rect("wall", "Tall Wall", 2.5, -10, 3.5, 10, "tall")
        local res = use("wk", { { 5, 1, 0 } })
        assert.is_false(res.valid)
        assert.is_true(has(res.reason, 'path blocked -- no path within 6"'), res.reason)
    end)

    it("OVG2 (OV-pass-norun / -chordorder / -run-zero). pass-over order is distance ALONG the curve", function()
        -- The witness round the rock is (0,0) -> (3.19, 1.38) -> (5, 0). X is
        -- overlapped by the first leg near its end (along 4.19); Y only by the
        -- second leg (along 3.47 + 1.14 = 4.61) -- though Y is nearer the
        -- origin in a straight line (4.16) and nearer its own leg's start (1.14).
        walker()
        rect("rock", "Tall Rock", 2.5, -0.5, 3.5, 0.5, "tall")
        card_unit("X", "player2", RAIDER, { 3.6, 1, 2.15 })
        card_unit("Y", "player2", RAIDER, { 4.1, 1, 0.7 })
        local seen = moves_seen()
        local res = use("wk", { { 5, 1, 0 } })
        assert.is_true(res.valid, tostring(res.reason))
        local path = seen[#seen].path
        assert.are.equal(3, #path, "fixture: a one-waypoint curve")
        local r = 1.0 - 0.001
        assert.is_true(Movement.segment_point_distance_inches(path[1], path[2], State.units.X.position) < r)
        assert.is_true(Movement.segment_point_distance_inches(path[1], path[2], State.units.Y.position) >= r)
        assert.are.same({ "X", "Y" }, res.passed_over)
    end)

    it("OVG3 (OV-standee-nopath). the standee walks the curve", function()
        local rec = recorder()
        walker()
        rect("rock", "Tall Rock", 2.5, -0.5, 3.5, 0.5, "tall")
        local seen = moves_seen()
        local res = use("wk", { { 5, 1, 0 } })
        assert.is_true(res.valid, tostring(res.reason))
        local path = seen[#seen].path
        -- S97: one glide along the route, from the origin to the end, with
        -- the corner on the way (a write near path[2]), and no eased leg
        assert.are.equal(0, #rec.of("standee_wk"))
        local got = {}
        for _, c in ipairs(rec.glide) do
            if c.guid == "standee_wk" then
                table.insert(got, c)
            end
        end
        assert.is_true(#got >= #path)
        assert.is_near(path[1][1], got[1].x, 1e-6)
        assert.is_near(path[1][3], got[1].z, 1e-6)
        assert.is_near(path[#path][1], got[#got].x, 1e-6)
        assert.is_near(path[#path][3], got[#got].z, 1e-6)
        local near = math.huge
        for _, c in ipairs(got) do
            near = math.min(near, math.sqrt((c.x - path[2][1]) ^ 2 + (c.z - path[2][3]) ^ 2))
        end
        -- S98: one tick of the glide is (route length / duration) x tick
        local len = 0
        for i = 2, #path do
            len = len + math.sqrt((path[i][1] - path[i - 1][1]) ^ 2 + (path[i][3] - path[i - 1][3]) ^ 2)
        end
        local one_tick = len / Bridge.PATH_GLIDE_DURATION_S * Bridge.PATH_GLIDE_TICK_S
        assert.is_true(near <= one_tick, "it rounds the corner")
    end)
end)
