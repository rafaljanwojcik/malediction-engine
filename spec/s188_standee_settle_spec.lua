-- S188 (owner, 2026-11-29, watching the pilot battle report: "Sigrith standee fell when being pushed away ...
-- we should fix it in the engine").
--
-- Found live in TTS: a pushed standee (Movement.force_push: an unlocked setPositionSmooth) toppled and stayed down
-- for the rest of the game, although other units walked afterwards and S185's settle check
-- (Bridge.schedule_upright_check) should have stood it up. Cause: the walk's ending did
-- `table.remove(w.queue, 1)` on an empty queue. MoonSharp THROWS there ("bad argument #1 to 'remove' (position out of
-- bounds)"); Lua 5.2 returns nil. The tick's pcall swallowed it, the error path settled the standee, and everything
-- after the remove in the walk's ending never ran (measured live: 11 walks, 0 settle checks).
--
--   W. a walk ends through its ending under MoonSharp's table.remove: the settle check runs, a queued walk still
--      follows.
--   P. a push or a pull schedules one settle check after the slide, and it stands the toppled standee up.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("phases")
require("movement")
require("geometry")
require("engagement")
require("combat")
require("actions")
require("terrain")
require("placement")
require("hud_compat")
require("bridge")
require("endgame")

-- MoonSharp's table.remove: a position outside 1..#t throws (measured in TTS 2026-11-29: remove(t, 1) on an empty
-- table and remove({5}, 2) both throw; remove(t) on an empty table returns nil).
local real_remove = table.remove
local function moonsharp_remove(t, pos)
    if pos == nil then
        return real_remove(t)
    end
    if pos < 1 or pos > #t then
        error("bad argument #1 to 'remove' (position out of bounds)")
    end
    return real_remove(t, pos)
end

local function world()
    local w = { objs = {}, smooth = 0 }
    function w.add(guid, at, rot)
        local o = _tts_mock.make_object({ guid = guid, type = "Custom_Model" })
        o.here = { x = at[1], y = at[2], z = at[3] }
        o.rot = rot or { 0, 0, 0 }
        o.locked = false
        o.getPosition = function()
            return { x = o.here.x, y = o.here.y, z = o.here.z }
        end
        o.setPosition = function(p)
            o.here = { x = p.x or p[1], y = p.y or p[2], z = p.z or p[3] }
        end
        o.setPositionSmooth = function(p)
            w.smooth = w.smooth + 1
            o.here = { x = p.x or p[1], y = p.y or p[2], z = p.z or p[3] }
        end
        o.getRotation = function()
            return { x = o.rot[1], y = o.rot[2], z = o.rot[3] }
        end
        o.setRotation = function(r)
            o.rot = { r.x or r[1], r.y or r[2], r.z or r[3] }
        end
        o.getLock = function()
            return o.locked
        end
        o.setLock = function(v)
            o.locked = v
        end
        o.isDestroyed = function()
            return false
        end
        o.isSmoothMoving = function()
            return false
        end
        w.objs[guid] = o
        return o
    end
    _G.getObjectFromGUID = function(guid)
        return w.objs[guid]
    end
    function w.run_out()
        for _ = 1, 4000 do
            if _tts_mock.wait_time_pending() == 0 then
                return
            end
            _tts_mock.wait_time_step()
        end
        error("the animation never finished")
    end
    return w
end

local function unit_at(uid, guid, pos, owner)
    State.add_test_unit({ unit_id = uid, guid = guid, owner = owner, position = { pos[1], pos[2], pos[3] } })
end

describe("S188: a standee that toppled is stood up again in TTS", function()
    local w, checks, real_check
    before_each(function()
        _tts_mock.snapshot()
        State.init()
        Bridge._path_walk_gen = {}
        Bridge._standee_walks = {}
        Bridge._standee_flights = {}
        _tts_mock.wait_time_defer(true)
        w = world()
        checks = 0
        real_check = Bridge.schedule_upright_check
        Bridge.schedule_upright_check = function()
            checks = checks + 1
            return real_check()
        end
        rawset(table, "remove", moonsharp_remove)
    end)
    after_each(function()
        rawset(table, "remove", real_remove)
        Bridge.schedule_upright_check = real_check
        _tts_mock.restore()
    end)

    it("W0. the stand-in removes like MoonSharp: out of bounds throws, no position does not", function()
        assert.is_false((pcall(table.remove, {}, 1)))
        assert.is_false((pcall(table.remove, { 5 }, 2)))
        assert.is_true((pcall(table.remove, {})))
        assert.are.equal(5, table.remove({ 5 }, 1))
    end)

    it("W1. a walk with nothing queued ends through its ending: the settle check runs once", function()
        w.add("g", { 0, 1.1, 0 })
        unit_at("u", "g", { 2, 1, 0 })
        Bridge.move_standee_along("g", { x = 2, y = 1, z = 0 }, { { 0, 1, 0 }, { 2, 1, 0 } })
        w.run_out()
        assert.are.equal(1, checks, "the settle check after the walk")
        assert.is_nil(Bridge._standee_walks.g, "the walk is over")
        assert.is_false(w.objs.g.locked)
        assert.is_near(2, w.objs.g.here.x, 1e-6)
    end)

    it("W2. a neighbour that lies on its side is upright after another unit's walk", function()
        w.add("g", { 0, 1.1, 0 })
        w.add("n", { 5, 1.9, 1.2 }, { 287, 20, 180 })
        unit_at("u", "g", { 2, 1, 0 })
        unit_at("v", "n", { 5, 1, 0 })
        Bridge.move_standee_along("g", { x = 2, y = 1, z = 0 }, { { 0, 1, 0 }, { 2, 1, 0 } })
        w.run_out()
        assert.are.same({ 0, 20, 0 }, w.objs.n.rot, "upright, yaw kept")
        assert.is_near(0, w.objs.n.here.z, 1e-6, "back on its unit's spot")
    end)

    it("W3. a queued second walk still follows the first", function()
        w.add("g", { 0, 1.1, 0 })
        unit_at("u", "g", { 2, 1, 0 })
        Bridge.move_standee_along("g", { x = 2, y = 1, z = 0 }, { { 0, 1, 0 }, { 2, 1, 0 } })
        State.units.u.position = { 2, 1, 3 }
        Bridge.move_standee_along("g", { x = 2, y = 1, z = 3 }, { { 2, 1, 0 }, { 2, 1, 3 } })
        w.run_out()
        assert.is_near(3, w.objs.g.here.z, 1e-6, "the second walk ran")
        assert.is_nil(Bridge._standee_walks.g)
        assert.is_true(checks >= 1, "and the last one settled")
    end)

    it("P1. a push schedules one settle check, and a pushed standee that toppled stands up", function()
        local o = w.add("p", { 3, 1.1, 0 })
        unit_at("target", "p", { 3, 1, 0 }, "player2")
        local res = Movement.force_push("target", { 0, 1, 0 }, 2)
        assert.is_true(res.moved)
        assert.are.equal(1, w.smooth, "the slide itself is unchanged")
        assert.are.equal(1, _tts_mock.wait_time_pending(), "one settle check is waiting")
        assert.is_near(Bridge.FORCED_SETTLE_S, _tts_mock.wait_time_seconds(1), 1e-6)
        o.rot = { 287, 20, 180 } -- it fell during the slide
        o.here = { x = o.here.x, y = 1.9, z = 1.2 }
        w.run_out()
        assert.are.equal(1, checks)
        assert.are.same({ 0, 20, 0 }, o.rot)
        assert.is_near(State.units.target.position[3] or State.units.target.position.z, o.here.z, 1e-6)
    end)

    it("P2. a pull schedules the settle check too", function()
        w.add("p", { 6, 1.1, 0 })
        unit_at("target", "p", { 6, 1, 0 }, "player2")
        local res = Movement.force_pull("target", { 0, 1, 0 }, 2)
        assert.is_true(res.moved)
        assert.are.equal(1, _tts_mock.wait_time_pending())
        w.run_out()
        assert.are.equal(1, checks)
    end)

    it("P3. a push that moves nothing schedules nothing", function()
        w.add("p", { 3, 1.1, 0 })
        unit_at("target", "p", { 3, 1, 0 }, "player2")
        local res = Movement.force_push("target", { 0, 1, 0 }, 0)
        assert.is_falsy(res.moved)
        assert.are.equal(0, _tts_mock.wait_time_pending())
    end)
end)
