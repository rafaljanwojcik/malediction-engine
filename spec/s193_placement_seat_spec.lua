-- S193 online fixes, stage S1A: the placement seat gate and its private lines.
--
--   1.1  Online (two seated humans, State.hot_seat == false), a terrain or husk
--        drop by a colour that is not the turn seat's is refused and the piece
--        goes home. A husk dropped during Blue's turn by Red used to count as
--        Blue's (B8). Hot seat, scripted (nil-colour) drops and bot turns are
--        unchanged; a turn seat whose colour nobody occupies falls open.
--   2.4  The placement refusal lines go to the dropping seat only, online,
--        through Bridge.tell (S1D's helper). Hot seat keeps printToAll.
require("spec.tts_mock")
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

local objs, said, told, saved

local function piece(guid, pos, size)
    local o = { type = "Generic", resting = true, destroyed = false, locked = true }
    o.pos = { x = pos[1], y = pos[2], z = pos[3] }
    local function v(p)
        return { x = p.x or p[1], y = p.y or p[2], z = p.z or p[3] }
    end
    o.getGUID = function()
        return guid
    end
    o.getName = function()
        return ""
    end
    o.getPosition = function()
        return { x = o.pos.x, y = o.pos.y, z = o.pos.z }
    end
    o.getRotation = function()
        return { x = 0, y = 0, z = 0 }
    end
    o.setPosition = function(p)
        o.pos = v(p)
    end
    o.setPositionSmooth = function(p)
        o.pos = v(p)
    end
    o.setRotation = function() end
    o.setLock = function(b)
        o.locked = b
    end
    o.isDestroyed = function()
        return o.destroyed
    end
    o.isSmoothMoving = function()
        return false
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
local BLUE_TRAY = { 8, 1.1, 19 }

local function terrain_turn(turn)
    State.bot_players = {}
    State.current_phase = "setup"
    Placement.reset()
    Placement.set_terrain_count(4)
    State.terrain_trays.player1 = {
        terrain_1 = { guid = "RED", tray_pos = RED_TRAY, size = "piece_1", size_area = 4.8, index = 1 },
    }
    State.terrain_trays.player2 = {
        terrain_1 = { guid = "BLUE", tray_pos = BLUE_TRAY, size = "piece_1", size_area = 4.8, index = 1 },
    }
    piece("RED", RED_TRAY, { 6, 4 })
    piece("BLUE", BLUE_TRAY, { 6, 4 })
    Placement.start()
    State.placement._activated = true
    State.placement.turn = turn
end

local function husk_turn(turn)
    State.bot_players = {}
    State.current_phase = "setup"
    Placement.reset()
    Placement.set_terrain_count(1)
    Placement.start()
    State.placement._activated = true
    State.placement.stage = "husks"
    State.placement.turn = turn
    State.husks = {}
    State.husk_tray = {
        HA = { position = { x = -20, y = 1, z = 0 }, rotation_y = 0 },
    }
    piece("HA", { -20, 1, 0 }, { 0.8, 0.8 })
end

---Two seated humans: the online table.
local function online(seated)
    seated = seated or { Red = true, Blue = true }
    _G.Player = setmetatable({}, { -- luacheck: ignore 122
        __index = function(_, color)
            return { color = color, seated = seated[color] == true }
        end,
    })
    State.hot_seat = false
end

local function at(o)
    return { o.pos.x, o.pos.y, o.pos.z }
end

before_each(function()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    Terrain.reset()
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    Bot._carrying = nil
    objs, said, told = {}, {}, {}
    saved = { tell = Bridge.tell }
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
    Bridge.tell = function(who, msg)
        table.insert(told, { who = who, msg = tostring(msg) })
        return true
    end
end)

after_each(function()
    Bridge.tell = saved.tell
    State.bot_players = {}
    State.pending_decision = nil
    _tts_mock.restore()
end)

describe("S193 1.1: the online placement seat gate", function()
    it("Blue drops its OWN terrain on Red's turn -- refused, home", function()
        terrain_turn(1)
        online()
        objs.BLUE.pos = { x = 0, y = 1.1, z = 0 }
        onObjectDrop("Blue", objs.BLUE)
        assert.is_nil(State.placement.pending_drop)
        assert.are.same(BLUE_TRAY, at(objs.BLUE))
    end)

    it("Blue drops Red's terrain on Red's turn -- refused, home", function()
        terrain_turn(1)
        online()
        objs.RED.pos = { x = 0, y = 1.1, z = 0 }
        onObjectDrop("Blue", objs.RED)
        assert.is_nil(State.placement.pending_drop)
        assert.are.same(RED_TRAY, at(objs.RED))
    end)

    it("Red drops a husk on Blue's husk turn -- refused, home (B8)", function()
        husk_turn(2)
        online()
        objs.HA.pos = { x = 0, y = 1, z = 0 }
        onObjectDrop("Red", objs.HA)
        assert.is_nil(State.placement.pending_drop)
        assert.are.same({ -20, 1, 0 }, at(objs.HA))
    end)

    it("the turn seat's own drop is accepted online", function()
        terrain_turn(1)
        online()
        objs.RED.pos = { x = 0, y = 1.1, z = 0 }
        onObjectDrop("Red", objs.RED)
        assert.are.equal("RED", State.placement.pending_drop and State.placement.pending_drop.guid)

        husk_turn(2)
        objs.HA.pos = { x = 0, y = 1, z = 0 }
        onObjectDrop("Blue", objs.HA)
        assert.are.equal("HA", State.placement.pending_drop and State.placement.pending_drop.guid)
    end)

    it("hot seat is unchanged: a Red-coloured husk drop on Blue's turn counts", function()
        husk_turn(2)
        objs.HA.pos = { x = 0, y = 1, z = 0 }
        onObjectDrop("Red", objs.HA)
        assert.are.equal("HA", State.placement.pending_drop and State.placement.pending_drop.guid)
    end)

    it("hot seat is read from State.hot_seat, not from the seat map", function()
        -- Both colours seated but the table is in hot-seat mode: the stored
        -- mode decides, as it does for every other per-seat gate.
        husk_turn(2)
        online()
        State.hot_seat = true
        objs.HA.pos = { x = 0, y = 1, z = 0 }
        onObjectDrop("Red", objs.HA)
        assert.are.equal("HA", State.placement.pending_drop and State.placement.pending_drop.guid)
    end)

    it("a scripted (nil-colour) drop is let through online", function()
        husk_turn(2)
        online()
        objs.HA.pos = { x = 0, y = 1, z = 0 }
        onObjectDrop(nil, objs.HA)
        assert.are.equal("HA", State.placement.pending_drop and State.placement.pending_drop.guid)
    end)

    it("falls open when nobody occupies the turn seat's colour (a disconnect)", function()
        husk_turn(2)
        online({ Red = true, Blue = false })
        objs.HA.pos = { x = 0, y = 1, z = 0 }
        onObjectDrop("Red", objs.HA)
        assert.are.equal("HA", State.placement.pending_drop and State.placement.pending_drop.guid)
    end)

    it("the turn seat's PENDING piece dragged off the mat by the other seat stays pending", function()
        husk_turn(2)
        online()
        objs.HA.pos = { x = 0, y = 1, z = 0 }
        onObjectDrop("Blue", objs.HA)
        local pd = State.placement.pending_drop
        assert.are.equal("HA", pd and pd.guid)
        objs.HA.pos = { x = -20, y = 1, z = 0 } -- Red drags it back to the tray
        onObjectDrop("Red", objs.HA)
        assert.are.equal(pd, State.placement.pending_drop, "Red cannot withdraw Blue's pending drop")
        assert.are.same(pd.position, at(objs.HA), "it goes back to its pending spot")
    end)

    it("the turn seat's PENDING piece re-dropped on the mat by the other seat goes back to its spot", function()
        husk_turn(2)
        online()
        objs.HA.pos = { x = 0, y = 1, z = 0 }
        onObjectDrop("Blue", objs.HA)
        local pd = State.placement.pending_drop
        objs.HA.pos = { x = 3, y = 1, z = 3 }
        onObjectDrop("Red", objs.HA)
        assert.are.equal(pd, State.placement.pending_drop)
        assert.are.same(pd.position, at(objs.HA))
    end)

    it("bot turns keep today's behaviour (the bot gate's own line)", function()
        husk_turn(2)
        online({ Red = true, Blue = false })
        State.bot_players = { player2 = true }
        objs.HA.pos = { x = 0, y = 1, z = 0 }
        onObjectDrop("Red", objs.HA)
        assert.is_nil(State.placement.pending_drop)
        local bot_lines = 0
        for _, s in ipairs(said) do
            if s:find("Bot", 1, true) then
                bot_lines = bot_lines + 1
            end
        end
        for _, t in ipairs(told) do
            if t.msg:find("Bot", 1, true) then
                bot_lines = bot_lines + 1
            end
        end
        assert.are.equal(1, bot_lines)
    end)
end)

describe("S193 2.4: placement refusal lines go to the dropping seat only, online", function()
    it("the seat gate's refusal is told to the dropper, not printed to all", function()
        husk_turn(2)
        online()
        objs.HA.pos = { x = 0, y = 1, z = 0 }
        onObjectDrop("Red", objs.HA)
        assert.are.same({}, said)
        assert.are.equal(1, #told)
        assert.are.equal("Red", told[1].who)
    end)

    it("the channel-shut refusal (_refuse_drop) is told to the dropper", function()
        husk_turn(2)
        online()
        State.placement._drops_open = false
        objs.HA.pos = { x = 0, y = 1, z = 0 }
        onObjectDrop("Blue", objs.HA)
        assert.are.same({}, said)
        assert.are.equal(1, #told)
        assert.are.equal("Blue", told[1].who)
        assert.is_truthy(told[1].msg:find("hasn't started", 1, true))
    end)

    it("the stage refusal (a husk during terrain) is told to the dropper", function()
        terrain_turn(1)
        online()
        State.husk_tray = { HA = { position = { x = -20, y = 1, z = 0 }, rotation_y = 0 } }
        piece("HA", { -20, 1, 0 }, { 0.8, 0.8 })
        objs.HA.pos = { x = 0, y = 1, z = 0 }
        onObjectDrop("Red", objs.HA)
        assert.are.same({}, said)
        assert.are.equal("Red", told[1] and told[1].who)
    end)

    it("the second-drop refusal is told to the dropper", function()
        terrain_turn(1)
        online()
        State.terrain_trays.player1.terrain_2 =
            { guid = "RED2", tray_pos = { -4, 1.1, -19 }, size = "piece_2", size_area = 4.8, index = 2 }
        piece("RED2", { -4, 1.1, -19 }, { 6, 4 })
        objs.RED.pos = { x = 0, y = 1.1, z = 0 }
        onObjectDrop("Red", objs.RED)
        assert.is_not_nil(State.placement.pending_drop)
        said, told = {}, {}
        objs.RED2.pos = { x = 8, y = 1.1, z = 8 }
        onObjectDrop("Red", objs.RED2)
        assert.are.same({}, said)
        assert.are.equal("Red", told[1] and told[1].who)
        assert.is_truthy(told[1].msg:find("already waiting", 1, true))
    end)

    it("a validation rejection is told to the dropper", function()
        husk_turn(1)
        online()
        local real_v, real_p = Placement.validate_husk_placement, Placement.project_husk_to_legal
        Placement.validate_husk_placement = function()
            return false, "stub: too close"
        end
        Placement.project_husk_to_legal = function()
            return nil
        end
        objs.HA.pos = { x = 0, y = 1, z = 0 }
        onObjectDrop("Red", objs.HA)
        Placement.validate_husk_placement, Placement.project_husk_to_legal = real_v, real_p
        assert.are.same({}, said)
        assert.are.equal("Red", told[1] and told[1].who)
        assert.is_truthy(told[1].msg:find("stub: too close", 1, true))
    end)

    it("hot seat keeps the public line", function()
        husk_turn(2)
        State.placement._drops_open = false
        objs.HA.pos = { x = 0, y = 1, z = 0 }
        onObjectDrop("Red", objs.HA)
        assert.are.equal(1, #said)
        assert.are.same({}, told)
    end)

    it("works without Bridge.tell loaded (falls back to printToAll)", function()
        husk_turn(2)
        online()
        Bridge.tell = nil
        State.placement._drops_open = false
        objs.HA.pos = { x = 0, y = 1, z = 0 }
        onObjectDrop("Blue", objs.HA)
        assert.are.equal(1, #said)
    end)
end)
