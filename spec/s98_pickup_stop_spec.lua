-- S98 fix round (review_bridge M1): a player picking up a standee that is
-- mid-glide (or mid-claim-flight) ends that motion at once. main.lua's
-- onObjectPickUp calls Bridge.stop_standee_motion(guid) before anything else,
-- so the engine never teleports the held model and the drop reads where the
-- hand let go.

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

describe("S98 fix round: onObjectPickUp ends a standee's motion", function()
    local o, writes
    before_each(function()
        _tts_mock.snapshot()
        State.init()
        State.current_phase = "deploy" -- no move preview
        Bridge._standee_walks = {}
        Bridge._standee_flights = {}
        _tts_mock.wait_time_defer(true)
        writes = 0
        o = _tts_mock.make_object({ guid = "g1", type = "Custom_Model" })
        o.here = { x = 0, y = 1.1, z = 0 }
        o.locked = false
        o.getPosition = function()
            return { x = o.here.x, y = o.here.y, z = o.here.z }
        end
        o.getRotation = function()
            return { x = 0, y = 0, z = 0 }
        end
        o.setPosition = function(p)
            writes = writes + 1
            o.here = { x = p.x or p[1], y = p.y or p[2], z = p.z or p[3] }
        end
        o.setPositionSmooth = o.setPosition
        o.setLock = function(v)
            o.locked = v
        end
        o.isDestroyed = function()
            return false
        end
        _G.getObjectFromGUID = function(g)
            return g == "g1" and o or nil
        end
        State.add_test_unit({ unit_id = "u", guid = "g1", position = { 4, 1, 0 } })
    end)
    after_each(function()
        _tts_mock.restore()
    end)

    it("PU1. a pickup mid-glide stops the glide: unlocked, no further write, State untouched", function()
        Bridge.move_standee_along("g1", { x = 4, y = 1, z = 0 }, { { 0, 1, 0 }, { 4, 1, 0 } })
        for _ = 1, 6 do
            _tts_mock.wait_time_step()
        end
        assert.is_true(o.locked)
        assert.is_true(Bridge.standee_in_motion("g1"))
        onObjectPickUp("Red", o)
        assert.is_false(o.locked, "the hand can move it")
        assert.is_false(Bridge.standee_in_motion("g1"))
        local n = writes
        for _ = 1, 200 do
            _tts_mock.wait_time_step()
        end
        assert.are.equal(n, writes, "the glide never wrote the held model again")
        assert.are.same({ 4, 1, 0 }, State.units.u.position)
    end)

    it("PU2. it is the first thing the pickup does, and a throw in it does not break the pickup", function()
        local order = {}
        local real_stop = Bridge.stop_standee_motion
        Bridge.stop_standee_motion = function(g)
            table.insert(order, "stop:" .. tostring(g))
            error("boom")
        end
        local real_get = o.getPosition
        o.getPosition = function()
            table.insert(order, "read")
            return real_get()
        end
        assert.has_no.errors(function()
            onObjectPickUp("Red", o)
        end)
        Bridge.stop_standee_motion = real_stop
        assert.are.equal("stop:g1", order[1])
        assert.are.equal("read", order[2], "the pickup position is still recorded after it")
    end)
end)
