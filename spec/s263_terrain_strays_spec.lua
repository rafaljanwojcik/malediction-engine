-- S263: terrain is judged against what lies on the mat, not only against the
-- records.
--
-- A player reported the Normal bot putting its terrain piece on top of the
-- player's piece. Reproduced live: one of the human's tray pieces lay on the
-- mat, NOT in State.terrain_pieces and not pending (no drop event reached
-- Placement._handle_drop -- a release more than 0.5" outside the mat envelope is
-- ignored on purpose, a lost drop event, ...). The validator read only the
-- records, so the bot's search, which validates through it, chose that spot.
--
-- A "stray" is a piece of either seat's tray that is live, not recorded, and
-- whose live position is inside the `_handle_drop` envelope (bb +/- 0.5) --
-- except the piece being judged, a piece a player holds, and the bot's own
-- piece while it carries it. A pending terrain drop that is not the judged
-- piece is an obstacle too (its pending footprint).
--
-- The shapes are the S85 fixtures (spec/s85_bot_placement_spec.lua): a 6 x 4
-- piece per seat, trays off the mat at z = -19 / +19.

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
require("flow")
require("test_harness")
require("main")
require("bot")

local PRISTINE_EVENTS = Events.snapshot()

local objs
local said

---The S85 stand-in for a TTS terrain piece: positions stick, it can die, it can
---be held.
local function piece(guid, pos, size, opts)
    opts = opts or {}
    local o = { type = "Generic", resting = true, destroyed = false, calls = {}, locked = false }
    o.pos = { x = pos[1], y = pos[2], z = pos[3] }
    o.rot = { x = 0, y = opts.yaw or 0, z = 0 }
    local function v(p)
        return { x = p.x or p[1], y = p.y or p[2], z = p.z or p[3] }
    end
    o.getGUID = function()
        return guid
    end
    o.getName = function()
        return opts.name or ""
    end
    o.getPosition = function()
        return { x = o.pos.x, y = o.pos.y, z = o.pos.z }
    end
    o.getRotation = function()
        return { x = o.rot.x, y = o.rot.y, z = o.rot.z }
    end
    o.setPosition = function(p)
        table.insert(o.calls, "setPosition")
        o.pos = v(p)
    end
    o.setPositionSmooth = function(p)
        table.insert(o.calls, "smooth")
        o.pos = v(p)
    end
    o.setRotation = function(r)
        o.rot = v(r)
    end
    o.setLock = function(b)
        table.insert(o.calls, "setLock")
        o.locked = b
    end
    o.getLock = function()
        return o.locked
    end
    o.isDestroyed = function()
        return o.destroyed
    end
    -- `moving` = gliding (a smooth move in flight): TTS swallows a second
    -- smooth move, so the sweep leaves it, and it lies on the mat meanwhile.
    o.moving = false
    o.isSmoothMoving = function()
        return o.moving
    end
    o.getBoundsNormalized = function()
        return { size = { x = size[1], y = 0.5, z = size[2] }, center = o.getPosition() }
    end
    o.getScale = function()
        return { x = 1, y = 1, z = 1 }
    end
    o.hasTag = function()
        return false
    end
    o.getCustomObject = function()
        return {}
    end
    objs[guid] = o
    return o
end

local RED_TRAY = { -8, 1.1, -19 }
local BIG_TRAY = { 8, 1.1, 19 }
local SMALL_TRAY = { 2, 1.1, 19 }

---The S85 terrain turn: Red (player1) one 6 x 4 piece, Blue (player2) a 6 x 4
---and a 2 x 2. `opts.no_bot` makes both seats human.
local function terrain_turn(opts)
    opts = opts or {}
    State.bot_players = opts.no_bot and {} or { player2 = true }
    State.current_phase = "setup"
    Placement.reset()
    Placement.set_terrain_count(4)
    State.terrain_trays.player1 = {
        terrain_1 = {
            guid = "RED",
            tray_pos = RED_TRAY,
            size = "piece_1",
            size_area = 4.8,
            index = 1,
            card_name = "Red rock",
        },
    }
    State.terrain_trays.player2 = {
        terrain_1 = { guid = "BIG", tray_pos = BIG_TRAY, size = "piece_1", size_area = 4.8, index = 1 },
        terrain_2 = { guid = "SMALL", tray_pos = SMALL_TRAY, size = "piece_2", size_area = 1.1, index = 2 },
    }
    piece("RED", RED_TRAY, { 6, 4 })
    piece("BIG", BIG_TRAY, { 6, 4 })
    piece("SMALL", SMALL_TRAY, { 2, 2 })
    Placement.start()
    State.placement._activated = true
    State.placement.turn = opts.turn or 2
end

---A 6 x 4 footprint centred at (x, z), yaw 0.
local function fp_at(x, z, yaw)
    return Geometry.obb_footprint({ x = x, y = 1.1, z = z }, { x = 6, y = 1, z = 4 }, yaw or 0)
end

---Put RED on the mat at (x, z) with no record and no drop (the live repro).
local function red_lies_at(x, z, yaw)
    objs.RED.pos = { x = x, y = 1.1, z = z }
    objs.RED.rot = { x = 0, y = yaw or 0, z = 0 }
end

local function lines_with(needle)
    local out = {}
    for _, s in ipairs(said) do
        if s:find(needle, 1, true) then
            table.insert(out, s)
        end
    end
    return out
end

local function search_to_end(item, n)
    for _ = 1, n or 20 do
        if not Bot._terrain_search_pending(item) then
            return true
        end
    end
    return false
end

---Every point keeps the spacing from `ofp` at the point and its four jitters.
local function assert_clear_of(pts, base, ofp)
    assert.is_true(#pts > 0, "the search kept points")
    local j = Bot.PLACE_JITTER
    for _, p in ipairs(pts) do
        for _, o in ipairs({ { 0, 0 }, { j, 0 }, { -j, 0 }, { 0, j }, { 0, -j } }) do
            local at = Geometry.transform_footprint(base, { p.x + o[1], p.z + o[2] }, p.yaw)
            local d = Geometry.polygon_min_distance(at, ofp)
            assert.is_true(
                d >= Placement.MIN_TERRAIN_SPACING,
                "point " .. p.x .. "," .. p.z .. " yaw " .. p.yaw .. " is " .. d .. '" from the stray'
            )
        end
    end
end

before_each(function()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    Terrain.reset()
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    Bot._carrying = nil
    Bot._last_carry = nil
    Bot._placement_plan = nil
    Bot._watch = nil
    Bot._cooldown = 0
    Bot._terrain_search = nil
    Bot._search_driver = nil
    objs = {}
    said = {}
    _G.getObjectFromGUID = function(g) -- luacheck: ignore 122
        local o = objs[g]
        if o and o.destroyed then
            return nil
        end
        return o
    end
    _G.printToAll = function(msg) -- luacheck: ignore 122
        table.insert(said, tostring(msg))
    end
    _G.printToColor = function(msg) -- luacheck: ignore 122
        table.insert(said, tostring(msg))
    end
end)

after_each(function()
    State.bot_players = {}
    State.pending_decision = nil
    _tts_mock.restore()
end)

-- =========================================================================
describe("S263 Placement.stray_obstacles", function()
    it("lists an unrecorded tray piece lying on the mat, with its footprint and name", function()
        terrain_turn()
        red_lies_at(0, 0)
        local strays = Placement.stray_obstacles("BIG")
        assert.are.equal(1, #strays)
        assert.are.equal("RED", strays[1].guid)
        assert.are.equal("Red rock", strays[1].card_name)
        assert.is_true(math.abs(strays[1].footprint.origin[1]) < 1e-6)
        assert.is_true(math.abs(strays[1].footprint.origin[2]) < 1e-6)
    end)

    it("lists nothing while every piece is in its tray", function()
        terrain_turn()
        assert.are.same({}, Placement.stray_obstacles("BIG"))
    end)

    it("leaves out the judged piece, a held piece, a carried piece and a recorded one", function()
        terrain_turn()
        red_lies_at(0, 0)
        assert.are.same({}, Placement.stray_obstacles("RED"), "the judged piece")
        objs.RED.held_by_color = "Red"
        assert.are.same({}, Placement.stray_obstacles("BIG"), "held")
        objs.RED.held_by_color = nil
        Bot._carrying = { guid = "RED" }
        assert.are.same({}, Placement.stray_obstacles("BIG"), "carried")
        Bot._carrying = nil
        State.terrain_pieces = { { guid = "RED", card_name = "Red rock", footprint = fp_at(0, 0) } }
        assert.are.same({}, Placement.stray_obstacles("BIG"), "recorded: the record rule applies, no double count")
    end)

    it("uses the envelope _handle_drop uses (bb +/- 0.5)", function()
        terrain_turn()
        -- A 0.2" piece: its bounds never reach the mat from past the edge, so
        -- only the centre envelope decides.
        objs.RED.getBoundsNormalized = function()
            return { size = { x = 0.2, y = 0.5, z = 0.2 } }
        end
        red_lies_at(0, 15.4)
        assert.are.equal(1, #Placement.stray_obstacles("BIG"))
        red_lies_at(0, 15.6)
        assert.are.equal(0, #Placement.stray_obstacles("BIG"))
        red_lies_at(-15.6, 0)
        assert.are.equal(0, #Placement.stray_obstacles("BIG"))
        red_lies_at(-15.4, 0)
        assert.are.equal(1, #Placement.stray_obstacles("BIG"))
    end)

    it("a destroyed piece is not a stray", function()
        terrain_turn()
        red_lies_at(0, 0)
        objs.RED.destroyed = true
        assert.are.same({}, Placement.stray_obstacles("BIG"))
    end)

    it("a destroyed handle (isDestroyed true) is not a stray", function()
        terrain_turn()
        red_lies_at(0, 0)
        objs.RED.destroyed = true
        _G.getObjectFromGUID = function(g) -- luacheck: ignore 122
            return objs[g] -- TTS hands back the dead handle
        end
        assert.are.same({}, Placement.stray_obstacles("BIG"))
    end)

    it("a stray lying turned is judged at its yaw", function()
        terrain_turn()
        red_lies_at(0, 0, 90) -- 4" across in x, 6" along z
        assert.is_true((Placement.validate_terrain_placement(fp_at(8.5, 0), { guid = "BIG" })), "3.5 in x")
        assert.is_false((Placement.validate_terrain_placement(fp_at(0, 7.5), { guid = "BIG" })), "2.5 in z")
    end)

    it("a pending terrain drop of another piece counts, by its pending footprint", function()
        terrain_turn()
        -- RED's object is back in its tray; its pending footprint is at (0, 0).
        State.placement.pending_drop = {
            guid = "RED",
            kind = "terrain",
            position = { 0, 1.1, 0 },
            rotation_y = 0,
            footprint = fp_at(0, 0),
            placing_player = "player1",
        }
        local strays = Placement.stray_obstacles("BIG")
        assert.are.equal(1, #strays)
        assert.are.equal("RED", strays[1].guid)
        assert.are.same({}, Placement.stray_obstacles("RED"), "not when it is the piece judged")
    end)
end)

-- =========================================================================
describe("S263 Placement.validate_terrain_placement against strays", function()
    it("refuses on top of and next to a stray, with the record rule's message", function()
        terrain_turn()
        red_lies_at(0, 0)
        local ok, why = Placement.validate_terrain_placement(fp_at(0, 0), { guid = "BIG" })
        assert.is_false(ok)
        assert.are.equal('must be at least 3" from Red rock', why)
        -- 2" rim gap: too close.
        assert.is_false((Placement.validate_terrain_placement(fp_at(8, 0), { guid = "BIG" })))
        -- 4" rim gap: legal.
        assert.is_true((Placement.validate_terrain_placement(fp_at(10, 0), { guid = "BIG" })))
    end)

    it("an fp-only call is today's record-only check", function()
        terrain_turn()
        red_lies_at(0, 0)
        assert.is_true((Placement.validate_terrain_placement(fp_at(0, 0))))
    end)

    it("accepts when the stray is the judged piece, held, off the envelope or carried", function()
        terrain_turn()
        red_lies_at(0, 0)
        assert.is_true((Placement.validate_terrain_placement(fp_at(0, 0), { guid = "RED" })), "judged")
        objs.RED.held_by_color = "Red"
        assert.is_true((Placement.validate_terrain_placement(fp_at(0, 0), { guid = "BIG" })), "held")
        objs.RED.held_by_color = nil
        Bot._carrying = { guid = "RED" }
        assert.is_true((Placement.validate_terrain_placement(fp_at(0, 0), { guid = "BIG" })), "carried")
        Bot._carrying = nil
        red_lies_at(0, 17.6) -- z 15.6..19.6: off the mat
        assert.is_true((Placement.validate_terrain_placement(fp_at(0, 10), { guid = "BIG" })), "off the mat")
    end)

    it("a recorded piece is judged by the record rule once", function()
        terrain_turn()
        red_lies_at(0, 0)
        State.terrain_pieces = { { guid = "RED", card_name = "Red record", footprint = fp_at(0, 0) } }
        local ok, why = Placement.validate_terrain_placement(fp_at(8, 0), { guid = "BIG" })
        assert.is_false(ok)
        assert.are.equal('must be at least 3" from Red record', why)
    end)

    it("a foreign pending piece blocks", function()
        terrain_turn()
        State.placement.pending_drop = {
            guid = "RED",
            kind = "terrain",
            position = { 0, 1.1, 0 },
            rotation_y = 0,
            footprint = fp_at(0, 0),
        }
        assert.is_false((Placement.validate_terrain_placement(fp_at(8, 0), { guid = "BIG" })))
        assert.is_true((Placement.validate_terrain_placement(fp_at(0, 0), { guid = "RED" })))
    end)

    it("the judged piece in a precomputed opts.strays is not its own obstacle", function()
        terrain_turn()
        local strays = { { guid = "RED", footprint = fp_at(0, 0), card_name = "Red rock" } }
        assert.is_true((Placement.validate_terrain_placement(fp_at(0, 0), { guid = "RED", strays = strays })))
        assert.is_false((Placement.validate_terrain_placement(fp_at(0, 0), { guid = "BIG", strays = strays })))
    end)

    it("a precomputed opts.strays is used as given (no fresh walk)", function()
        terrain_turn()
        red_lies_at(0, 0)
        local walks = 0
        local real = Placement.stray_obstacles
        Placement.stray_obstacles = function(...)
            walks = walks + 1
            return real(...)
        end
        assert.is_true((Placement.validate_terrain_placement(fp_at(0, 0), { guid = "BIG", strays = {} })))
        assert.are.equal(0, walks)
        assert.is_false((Placement.validate_terrain_placement(fp_at(0, 0), { guid = "BIG" })))
        assert.are.equal(1, walks)
    end)

    it("with no strays the verdicts and reasons are unchanged over a sweep", function()
        terrain_turn()
        State.terrain_pieces = { { guid = "X", card_name = "Placed", footprint = fp_at(-4, 2) } }
        for x = -14, 14, 1.5 do
            for z = -14, 14, 1.5 do
                for _, yaw in ipairs({ 0, 90 }) do
                    local fp = fp_at(x, z, yaw)
                    local a1, a2 = Placement.validate_terrain_placement(fp)
                    local b1, b2 = Placement.validate_terrain_placement(fp, { guid = "BIG" })
                    assert.are.equal(a1, b1)
                    assert.are.equal(a2, b2)
                end
            end
        end
    end)
end)

-- =========================================================================
describe("S263 Placement.project_terrain_to_legal against strays", function()
    it("pushes away from a stray and the result is legal against it", function()
        terrain_turn()
        red_lies_at(0, 0)
        -- 2.7" rim gap: 0.35" short, inside the 0.5" tolerance.
        local fp = fp_at(8.7, 0)
        assert.is_false((Placement.validate_terrain_placement(fp, { guid = "BIG" })))
        local corrected = Placement.project_terrain_to_legal(fp, 0, { guid = "BIG" })
        assert.is_not_nil(corrected)
        assert.is_true(corrected.origin[1] > 8.7 + 0.3)
        assert.is_true((Placement.validate_terrain_placement(corrected, { guid = "BIG" })))
        assert.is_true(Geometry.polygon_min_distance(corrected, fp_at(0, 0)) >= Placement.MIN_TERRAIN_SPACING)
    end)

    it("a push away from one stray that lands too close to another is refused", function()
        terrain_turn()
        red_lies_at(0, 0) -- z -2..2
        objs.SMALL.pos = { x = 0, y = 1.1, z = 12.8 } -- 2 x 2: z 11.8..13.8
        -- BIG at z 6.7 (z 4.7..8.7): 2.7" from RED, 3.1" from SMALL. The push
        -- (+z, 0.35") clears RED and leaves it 2.75" from SMALL.
        local fp = fp_at(0, 6.7)
        assert.are.equal(2, #Placement.stray_obstacles("BIG"))
        assert.is_nil(Placement.project_terrain_to_legal(fp, 0, { guid = "BIG" }))
    end)

    it("gives up when the stray is farther than the tolerance away from legal", function()
        terrain_turn()
        red_lies_at(0, 0)
        assert.is_nil(Placement.project_terrain_to_legal(fp_at(2, 0), 0, { guid = "BIG" }))
    end)
end)

-- =========================================================================
describe("S263 a human drop next to a stray", function()
    ---Red (human) drops its piece at (x, z) by script, through _handle_drop.
    local function red_drops_at(x, z)
        objs.RED.pos = { x = x, y = 1.1, z = z }
        return Placement._handle_drop(objs.RED, nil)
    end

    -- A stray still gliding home (swept a moment ago: live, its position is
    -- still on the mat) blocks a drop like a recorded piece.
    it("on top of a gliding stray: refused like on top of a recorded piece, home, no pending", function()
        terrain_turn({ no_bot = true, turn = 1 })
        objs.BIG.pos = { x = 0, y = 1.1, z = 0 } -- Blue's piece lies there, unrecorded
        objs.BIG.moving = true
        assert.is_true(red_drops_at(0, 1))
        assert.is_nil(State.placement.pending_drop)
        assert.are.equal(RED_TRAY[1], objs.RED.pos.x)
        assert.are.equal(RED_TRAY[3], objs.RED.pos.z)
        assert.are.equal(1, #lines_with('Placement rejected: must be at least 3" from'))
        -- The gliding piece was not touched again.
        assert.are.same({}, objs.BIG.calls)
        assert.are.equal(0, #lines_with("without being placed"))
    end)

    it("the same drop with Blue's piece in its tray is accepted (control), no sweep line", function()
        terrain_turn({ no_bot = true, turn = 1 })
        assert.is_true(red_drops_at(0, 1))
        assert.is_not_nil(State.placement.pending_drop)
        assert.are.equal(0, #lines_with("without being placed"))
    end)

    it("just short of the spacing: nudged clear of the gliding stray", function()
        terrain_turn({ no_bot = true, turn = 1 })
        objs.BIG.pos = { x = 0, y = 1.1, z = 0 }
        objs.BIG.moving = true
        assert.is_true(red_drops_at(8.7, 0))
        local pd = State.placement.pending_drop
        assert.is_not_nil(pd)
        assert.is_true(pd.position[1] > 9)
        assert.is_true(Geometry.polygon_min_distance(pd.footprint, fp_at(0, 0)) >= Placement.MIN_TERRAIN_SPACING)
        assert.are.equal(1, #lines_with("nudged"))
    end)

    it("a pending piece that slid next to a stray is not registered there (repend)", function()
        terrain_turn({ no_bot = true, turn = 1 })
        assert.is_true(red_drops_at(10, 0))
        local pd = State.placement.pending_drop
        assert.is_not_nil(pd)
        -- Blue's piece is put on the mat meanwhile; Red's slides to 2" from it.
        objs.BIG.pos = { x = 0, y = 1.1, z = 0 }
        objs.RED.pos = { x = 8, y = 1.1, z = 0 }
        local where, o, x, y, z = Placement._pending_piece_state(pd)
        assert.are.equal("moved", where)
        assert.is_false(Placement._repend_where_it_rests(pd, o, x, y, z))
        -- Without the stray the same slide re-pends.
        objs.BIG.pos = { x = BIG_TRAY[1], y = BIG_TRAY[2], z = BIG_TRAY[3] }
        assert.is_true(Placement._repend_where_it_rests(pd, o, x, y, z))
    end)
end)

-- =========================================================================
describe("S263 the bot's terrain search and strays", function()
    local base

    before_each(function()
        base = fp_at(BIG_TRAY[1], BIG_TRAY[3])
    end)

    it("the stray lies on the search's best point (control)", function()
        terrain_turn()
        local pts = Bot.terrain_points("BIG", 6)
        local first = Geometry.transform_footprint(base, { pts[1].x, pts[1].z }, pts[1].yaw)
        assert.is_true(Geometry.polygon_min_distance(first, fp_at(0, 0)) < Placement.MIN_TERRAIN_SPACING)
    end)

    it("Bot.terrain_points keeps no point within spacing of the stray", function()
        terrain_turn()
        red_lies_at(0, 0)
        assert_clear_of(Bot.terrain_points("BIG", 6), base, fp_at(0, 0))
    end)

    it("the driver path keeps no point within spacing of a gliding stray", function()
        terrain_turn()
        red_lies_at(0, 0)
        objs.RED.moving = true -- swept, still on its way home
        local item = Bot.next_item()
        assert.is_true(search_to_end(item), "the search ends")
        local pts = Bot._terrain_search_result("BIG")
        assert.is_not_nil(pts)
        assert_clear_of(pts, base, fp_at(0, 0))
    end)

    it("the stray list is computed once per search (probe calls)", function()
        terrain_turn()
        red_lies_at(0, 0)
        objs.RED.moving = true
        local probes, walks = {}, 0
        local real_probe, real_walk = Geometry.probe_footprint, Placement.stray_obstacles
        Geometry.probe_footprint = function(g, o)
            probes[g] = (probes[g] or 0) + 1
            return real_probe(g, o)
        end
        Placement.stray_obstacles = function(...)
            walks = walks + 1
            return real_walk(...)
        end
        Bot.terrain_points("BIG", 6)
        assert.are.equal(1, walks)
        assert.are.equal(1, probes.RED)
        assert.are.equal(1, probes.BIG)
        probes, walks = {}, 0
        assert.is_true(search_to_end(Bot.next_item()), "the search ends")
        assert.are.equal(1, walks)
        assert.are.equal(1, probes.RED)
        assert.are.equal(1, probes.BIG)
    end)

    it("a finished search is not reused when a stray appears, moves, turns or leaves", function()
        terrain_turn()
        objs.RED.moving = true -- gliding: the sweep leaves it where it lies
        local item = Bot.next_item()
        assert.is_true(search_to_end(item))
        assert.is_not_nil(Bot._terrain_search_result("BIG"), "reused while nothing changed")
        red_lies_at(0, 0)
        assert.is_nil(Bot._terrain_search_result("BIG"), "appears")
        assert.is_true(search_to_end(item))
        assert.is_not_nil(Bot._terrain_search_result("BIG"))
        red_lies_at(5, 0)
        assert.is_nil(Bot._terrain_search_result("BIG"), "moves")
        assert.is_true(search_to_end(item))
        assert.is_not_nil(Bot._terrain_search_result("BIG"))
        red_lies_at(5, 0, 90)
        assert.is_nil(Bot._terrain_search_result("BIG"), "turns")
        assert.is_true(search_to_end(item))
        assert.is_not_nil(Bot._terrain_search_result("BIG"))
        red_lies_at(RED_TRAY[1], RED_TRAY[3])
        assert.is_nil(Bot._terrain_search_result("BIG"), "leaves")
    end)

    it("a finished search is not reused when a foreign pending piece appears", function()
        terrain_turn()
        local item = Bot.next_item()
        assert.is_true(search_to_end(item))
        State.placement.pending_drop = {
            guid = "RED",
            kind = "terrain",
            position = { 0, 1.1, 0 },
            rotation_y = 0,
            footprint = fp_at(0, 0),
        }
        assert.is_nil(Bot._terrain_search_result("BIG"))
    end)

    it("with no strays the search is identical to one with the stray code stubbed out", function()
        terrain_turn()
        State.terrain_pieces = { { guid = "X", card_name = "Placed", footprint = fp_at(-4, 2) } }
        local function run()
            Bot._terrain_search = nil
            local pts = Bot.terrain_points("BIG", 8)
            local calls = Bot._last_terrain_search.calls
            Bot._terrain_search = nil
            assert.is_true(search_to_end(Bot.next_item()))
            return pts, calls, Bot._terrain_search_result("BIG"), Bot._terrain_search.calls
        end
        local p1, c1, d1, dc1 = run()
        local real_walk, real_sig, real_sweep =
            Placement.stray_obstacles, Placement.stray_signature, Placement.sweep_strays
        Placement.sweep_strays = function()
            return {}
        end
        Placement.stray_obstacles = function()
            return {}
        end
        Placement.stray_signature = function()
            return ""
        end
        local p2, c2, d2, dc2 = run()
        -- And the pre-S263 validator: the fp-only call, opts dropped.
        local real_val = Placement.validate_terrain_placement
        Placement.validate_terrain_placement = function(fp)
            return real_val(fp)
        end
        local p3, c3, d3, dc3 = run()
        Placement.validate_terrain_placement = real_val
        Placement.stray_obstacles, Placement.stray_signature = real_walk, real_sig
        Placement.sweep_strays = real_sweep
        assert.are.same(p2, p1)
        assert.are.equal(c2, c1)
        assert.are.same(d2, d1)
        assert.are.equal(dc2, dc1)
        assert.are.same(p3, p1)
        assert.are.equal(c3, c1)
        assert.are.same(d3, d1)
        assert.are.equal(dc3, dc1)
    end)
end)

-- =========================================================================
-- Owner decision (S263): at each terrain placement moment the game itself
-- sends unrecorded pieces lying on the mat back to their trays.
describe("S263 Placement.sweep_strays", function()
    local ONE = "A terrain piece was on the battlefield without being placed: returned to its tray."

    it("sends a stray to its tray, unlocks it, and says so once", function()
        terrain_turn()
        red_lies_at(0, 0)
        objs.RED.locked = true
        local sent = Placement.sweep_strays()
        assert.are.same({ "RED" }, sent)
        assert.are.equal(RED_TRAY[1], objs.RED.pos.x)
        assert.are.equal(RED_TRAY[3], objs.RED.pos.z)
        assert.is_false(objs.RED.locked)
        assert.are.same({ ONE }, lines_with("without being placed"))
    end)

    it("several strays: one line, the plural form", function()
        terrain_turn()
        red_lies_at(0, 0)
        objs.BIG.pos = { x = 8, y = 1.1, z = 8 }
        local sent = Placement.sweep_strays()
        assert.are.same({ "RED", "BIG" }, sent)
        local lines = lines_with("without being placed")
        assert.are.equal(1, #lines)
        assert.are.equal(
            "2 terrain pieces were on the battlefield without being placed: returned to their trays.",
            lines[1]
        )
    end)

    it("does nothing and says nothing when the mat is clean", function()
        terrain_turn()
        assert.are.same({}, Placement.sweep_strays())
        assert.are.same({}, said)
        assert.are.same({}, objs.RED.calls)
    end)

    it("leaves the pending piece, a held one, the carried one, the excepted one and a gliding one", function()
        terrain_turn()
        local function untouched(g)
            assert.are.same({}, objs[g].calls, g)
        end
        red_lies_at(0, 0)
        State.placement.pending_drop = {
            guid = "RED",
            kind = "terrain",
            position = { 0, 1.1, 0 },
            rotation_y = 0,
            footprint = fp_at(0, 0),
        }
        assert.are.same({}, Placement.sweep_strays())
        untouched("RED")
        State.placement.pending_drop = nil
        objs.RED.held_by_color = "Red"
        assert.are.same({}, Placement.sweep_strays())
        objs.RED.held_by_color = nil
        Bot._carrying = { guid = "RED" }
        assert.are.same({}, Placement.sweep_strays())
        Bot._carrying = nil
        assert.are.same({}, Placement.sweep_strays({ except = "RED" }))
        objs.RED.moving = true
        assert.are.same({}, Placement.sweep_strays())
        untouched("RED")
        assert.are.same({}, said)
    end)

    it("a stale handle that throws is skipped, never an error", function()
        terrain_turn()
        red_lies_at(0, 0)
        objs.RED.setPositionSmooth = function()
            error("stale")
        end
        local ok, sent = pcall(Placement.sweep_strays)
        assert.is_true(ok)
        assert.are.same({}, sent)
        assert.are.same({}, lines_with("without being placed"))
    end)
end)

-- =========================================================================
describe("S263 a piece whose centre is off the mat but whose footprint is on it", function()
    it("is a stray (obstacle and swept) when not at its tray slot", function()
        terrain_turn()
        -- Centre 1" past the south edge (outside the 0.5" envelope); 6 x 4, so
        -- it covers z -18..-14: 1" of it lies on the mat.
        red_lies_at(0, -16)
        local strays = Placement.stray_obstacles("BIG")
        assert.are.equal(1, #strays)
        assert.is_false((Placement.validate_terrain_placement(fp_at(0, -11), { guid = "BIG" })))
        assert.are.same({ "RED" }, Placement.sweep_strays())
    end)

    it("is judged at its yaw: turned, the same centre reaches the mat", function()
        terrain_turn()
        red_lies_at(0, -17.5, 90) -- 4 x 6 now: z -20.5..-14.5
        assert.are.equal(1, #Placement.stray_obstacles("BIG"))
    end)

    it("a piece settled a few tenths off its slot is still at its slot", function()
        terrain_turn()
        State.terrain_trays.player1.terrain_1.tray_pos = { 0, 1.1, -16 }
        red_lies_at(0.3, -16.2)
        assert.are.same({}, Placement.stray_obstacles("BIG"))
        red_lies_at(0, -16.6) -- 0.6" off: no longer at its slot, and on the mat
        assert.are.equal(1, #Placement.stray_obstacles("BIG"))
    end)

    it("is not a stray when its footprint stays off the mat", function()
        terrain_turn()
        red_lies_at(0, -17.5) -- z -19.5..-15.5
        assert.are.same({}, Placement.stray_obstacles("BIG"))
        assert.are.same({}, Placement.sweep_strays())
    end)

    it("is never a stray while it rests at its tray slot, even reaching onto the mat", function()
        terrain_turn()
        State.terrain_trays.player1.terrain_1.tray_pos = { 0, 1.1, -16 }
        red_lies_at(0, -16)
        assert.are.same({}, Placement.stray_obstacles("BIG"))
        assert.are.same({}, Placement.sweep_strays())
    end)
end)

-- =========================================================================
describe("S263 tray slots are never strays", function()
    it("every slot centre lies outside the drop envelope, both seats, 1..8 pieces, every layout", function()
        for _, player in ipairs({ "player1", "player2" }) do
            for n = 1, 8 do
                for _, bag_x in ipairs({ false, 19, -19 }) do
                    local slots = Placement.compute_terrain_tray_slots(player, n, bag_x or nil)
                    for key, p in pairs(slots) do
                        assert.is_false(
                            Placement._in_drop_envelope(p[1], p[3]),
                            player .. " " .. n .. " " .. tostring(bag_x) .. " " .. key
                        )
                    end
                end
            end
        end
    end)

    it("a full tray of large pieces resting turned in their slots is never swept or an obstacle", function()
        for _, player in ipairs({ "player1", "player2" }) do
            for n = 1, 8 do
                for _, bag_x in ipairs({ false, 19, -19 }) do
                    State.init()
                    objs = {}
                    Placement.reset()
                    local slots = Placement.compute_terrain_tray_slots(player, n, bag_x or nil)
                    State.terrain_trays[player] = {}
                    for key, p in pairs(slots) do
                        local g = player .. key
                        State.terrain_trays[player][key] = { guid = g, tray_pos = p }
                        -- 7.6" square (the largest shipped piece) at 45 degrees:
                        -- its corners reach 5.4" from the centre, onto the mat.
                        piece(g, { p[1], p[2], p[3] }, { 7.6, 7.6 }, { yaw = 45 })
                    end
                    assert.are.same({}, Placement.stray_obstacles(nil), player .. " " .. n)
                    assert.are.same({}, Placement.sweep_strays(), player .. " " .. n)
                end
            end
        end
        assert.are.same({}, said)
    end)
end)

-- =========================================================================
describe("S263 every terrain placement moment sweeps", function()
    local function big_lies_on_the_mat()
        objs.BIG.pos = { x = -8, y = 1.1, z = 8 }
    end
    local function big_home()
        return objs.BIG.pos.x == BIG_TRAY[1] and objs.BIG.pos.z == BIG_TRAY[3]
    end

    it("(a) a human terrain drop sweeps, never the dropped piece", function()
        terrain_turn({ no_bot = true, turn = 1 })
        big_lies_on_the_mat()
        objs.RED.pos = { x = 10, y = 1.1, z = 0 }
        assert.is_true(Placement._handle_drop(objs.RED, nil))
        assert.is_true(big_home())
        assert.are.equal(10, objs.RED.pos.x)
        assert.is_not_nil(State.placement.pending_drop)
        assert.are.equal(1, #lines_with("without being placed"))
    end)

    it("(a) a drop refused by a gate sweeps nothing", function()
        terrain_turn({ no_bot = true, turn = 1 })
        big_lies_on_the_mat()
        objs.BIG.pos = { x = -8, y = 1.1, z = 8 }
        -- Blue's piece dropped on Red's turn: the ownership gate refuses it.
        objs.SMALL.pos = { x = 8, y = 1.1, z = -8 }
        assert.is_true(Placement._handle_drop(objs.SMALL, nil))
        assert.is_false(big_home())
        assert.are.equal(0, #lines_with("without being placed"))
    end)

    it("(b) the confirm sweeps, never the pending piece", function()
        terrain_turn({ no_bot = true, turn = 1 })
        objs.RED.pos = { x = 10, y = 1.1, z = 0 }
        assert.is_true(Placement._handle_drop(objs.RED, nil))
        assert.is_not_nil(State.placement.pending_drop)
        big_lies_on_the_mat()
        Placement.confirm_pending()
        assert.is_true(big_home())
        assert.are.equal(10, objs.RED.pos.x)
        assert.are.equal(1, #State.terrain_pieces)
        assert.are.equal(1, #lines_with("without being placed"))
    end)

    it("(b) a confirm that turns into a cancel still sweeps (the sweep comes first)", function()
        terrain_turn({ no_bot = true, turn = 1 })
        objs.RED.pos = { x = 10, y = 1.1, z = 0 }
        assert.is_true(Placement._handle_drop(objs.RED, nil))
        assert.is_not_nil(State.placement.pending_drop)
        big_lies_on_the_mat()
        objs.RED.pos = { x = 30, y = 1.1, z = 0 } -- dragged off the mat: the confirm cancels
        Placement.confirm_pending()
        assert.is_nil(State.placement.pending_drop)
        assert.are.equal(0, #State.terrain_pieces)
        assert.are.equal(1, State.placement.turn, "no turn change, so no _advance_turn sweep")
        assert.is_true(big_home())
    end)

    it("(c) a skip proposal sweeps", function()
        terrain_turn({ no_bot = true, turn = 1 })
        big_lies_on_the_mat()
        Placement.request_skip("player1")
        assert.is_true(big_home())
        assert.is_true(State.placement.skip_request.p1)
        assert.are.equal(1, #lines_with("without being placed"))
    end)

    it("(d) the bot starting a terrain search sweeps", function()
        terrain_turn()
        red_lies_at(0, 0)
        assert.is_true(search_to_end(Bot.next_item()))
        assert.are.equal(RED_TRAY[1], objs.RED.pos.x)
        assert.are.equal(RED_TRAY[3], objs.RED.pos.z)
        assert.are.equal(1, #lines_with("without being placed"))
    end)

    it("(d) the bot's terrain carry sweeps, never its own piece", function()
        terrain_turn()
        red_lies_at(0, 0)
        local swept = nil
        local real = Placement.sweep_strays
        Placement.sweep_strays = function(o)
            local sent = real(o)
            swept = swept or { except = o and o.except, sent = sent, big_x = objs.BIG.pos.x }
            return sent
        end
        Bot.carry("player2", "BIG", { 10, 0 }, 0)
        Placement.sweep_strays = real
        assert.is_not_nil(swept)
        assert.are.equal("BIG", swept.except)
        assert.are.same({ "RED" }, swept.sent)
        assert.are.equal(BIG_TRAY[1], swept.big_x, "swept before the carry moved its piece")
    end)

    it("(d) a husk carry does not sweep", function()
        terrain_turn()
        red_lies_at(0, 0)
        State.husk_tray = { HA = { position = { x = -20, y = 1, z = 0 }, rotation_y = 0 } }
        piece("HA", { -20, 1, 0 }, { 0.8, 0.8 })
        local calls = 0
        local real = Placement.sweep_strays
        Placement.sweep_strays = function(o)
            calls = calls + 1
            return real(o)
        end
        Bot.carry("player2", "HA", { 0, 8 }, 0)
        Placement.sweep_strays = real
        assert.are.equal(0, calls)
    end)

    it("(e) a turn change in a terrain stage sweeps", function()
        terrain_turn({ no_bot = true, turn = 1 })
        big_lies_on_the_mat()
        Placement._advance_turn()
        assert.are.equal(2, State.placement.turn)
        assert.is_true(big_home())
        assert.are.equal(1, #lines_with("without being placed"))
    end)

    it("(e) no sweep once the stage is husks", function()
        terrain_turn({ no_bot = true, turn = 1 })
        State.placement.stage = "husks"
        big_lies_on_the_mat()
        Placement._advance_turn()
        assert.is_false(big_home())
        assert.are.equal(0, #lines_with("without being placed"))
    end)

    it("(e) a sub-stage change sweeps", function()
        terrain_turn({ no_bot = true, turn = 1 })
        local stage = State.placement.stage
        Placement._advance_turn()
        big_lies_on_the_mat()
        Placement._advance_turn()
        assert.are_not.equal(stage, State.placement.stage)
        assert.is_true(big_home())
    end)
end)
