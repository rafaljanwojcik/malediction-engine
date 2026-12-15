-- S249 (owner, 2026-12-15, on a charge that went round a blocker: "this movement shouldnt nudge the other unit, its
-- almost falling on side"). A glide may pass another base with no gap, and standees are loose physics objects. While
-- a glide runs, the standees beside its route are held locked; they are released when the glide ends.
--
--   H1  a standee beside the route is locked during the glide and unlocked at its end; a far one is never touched
--   H2  a standee that was locked already, or is in a player's hand, is left as it was
--   H3  the timed backstop releases the hold when the glide never reaches its end
--   H4  a session reset releases the hold

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")
local PRISTINE_EVENTS = Events.snapshot()

local objs, real_get

local function standee(id, pos, locked, held)
    local o = { pos = { x = pos[1], y = 1.1, z = pos[2] }, locked = locked or false, held_by_color = held, log = {} }
    o.getPosition = function()
        return o.pos
    end
    o.setPosition = function(p)
        o.pos = { x = p.x or p[1], y = p.y or p[2], z = p.z or p[3] }
    end
    o.setPositionSmooth = o.setPosition
    o.getLock = function()
        return o.locked
    end
    o.setLock = function(v)
        o.locked = v
        o.log[#o.log + 1] = v
    end
    o.isDestroyed = function()
        return false
    end
    o.getRotation = function()
        return { x = 0, y = 0, z = 0 }
    end
    objs["standee_" .. id] = o
    State.add_test_unit({
        unit_id = id,
        owner = "player1",
        card_name = "Boneclaw Raider",
        position = { pos[1], 1, pos[2] },
        guid = "standee_" .. id,
        stats = { hp = 5, spd = 6 },
        max_health = 5,
        base_radius = 0.5,
    })
    return o
end

before_each(function()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    Bridge._standee_walks = {}
    Bridge._glide_holds = {}
    objs = {}
    real_get = _G.getObjectFromGUID
    _G.getObjectFromGUID = function(g)
        return objs[g]
    end
end)

after_each(function()
    _G.getObjectFromGUID = real_get
    _tts_mock.wait_time_defer(false)
    _tts_mock.restore()
end)

-- The mover goes from (0,0) to (6,0); NEAR stands 1.05" off the route (bases 0.05" apart), FAR 4" off it.
local function board()
    local m = standee("M", { 0, 0 })
    local near = standee("NEAR", { 3, 1.05 })
    local far = standee("FAR", { 3, 4 })
    return m, near, far
end

describe("S249: a glide holds the standees beside its route", function()
    it("H1. beside the route: locked during the glide, unlocked at its end; a far one is never touched", function()
        local _, near, far = board()
        local held = Bridge.hold_glide_neighbours("standee_M", { { 0, 0 }, { 6, 0 } })
        assert.are.same({ "standee_NEAR" }, held)
        assert.is_true(near.locked)
        assert.are.same({}, far.log)
        Bridge.release_glide_holds("standee_M")
        assert.is_false(near.locked)
        assert.is_nil(Bridge._glide_holds["standee_M"])
        -- and through a whole walk: locked once, unlocked once, by the walk itself
        near.log = {}
        State.units.M.position = { 6, 1, 0 }
        Bridge.move_standee_along("standee_M", { x = 6, y = 1.1, z = 0 }, nil)
        assert.are.same({ true, false }, near.log)
        assert.are.same({}, far.log)
        assert.is_near(6, objs.standee_M.pos.x, 1e-6)
    end)

    it("H2. a standee locked already, or in a player's hand, is left as it was", function()
        standee("M", { 0, 0 })
        local pinned = standee("PIN", { 2, 1.05 }, true)
        local in_hand = standee("HAND", { 4, 1.05 }, false, "Red")
        local held = Bridge.hold_glide_neighbours("standee_M", { { 0, 0 }, { 6, 0 } })
        assert.are.same({}, held)
        Bridge.release_glide_holds("standee_M")
        assert.is_true(pinned.locked, "it was locked before the glide and stays locked")
        assert.are.same({}, pinned.log)
        assert.are.same({}, in_hand.log)
    end)

    it("H3. the timed backstop releases the hold when the glide never reaches its end", function()
        local _, near = board()
        _tts_mock.wait_time_defer(true)
        State.units.M.position = { 6, 1, 0 }
        Bridge.move_standee_along("standee_M", { x = 6, y = 1.1, z = 0 }, nil)
        assert.is_true(near.locked, "held while the glide waits to start")
        -- the walker is dropped (a pickup); its ticks then stop without reaching the end
        Bridge._standee_walks["standee_M"] = nil
        _tts_mock.wait_time_step()
        assert.is_false(near.locked)
    end)

    it("H4. a session reset releases the hold", function()
        local _, near = board()
        Bridge.hold_glide_neighbours("standee_M", { { 0, 0 }, { 6, 0 } })
        assert.is_true(near.locked)
        Bridge.reset_session_caches()
        assert.is_false(near.locked)
    end)
end)
