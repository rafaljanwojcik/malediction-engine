-- S97 glide fix round 2 (verifier ver2: N1, N2, N3 and the unguarded queued
-- start). A physical world, the verifier's: a standee has a position, a lock,
-- and an in-flight smooth move that lands on `land()`.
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
require("effects.legacies")

local W
local function world()
    W = { objs = {}, log = {} }
    _G.getObjectFromGUID = function(guid)
        local o = W.objs[guid]
        if o and o.bagged then
            return nil
        end
        return o
    end
    return W
end
local function standee(guid, at, locked)
    local o = _tts_mock.make_object({ guid = guid })
    o.at = { x = at[1], y = at[2], z = at[3] }
    o.locked = locked or false
    o.target = nil
    o.setPosition = function(p)
        o.at = { x = p.x or p[1], y = p.y or p[2], z = p.z or p[3] }
        o.target = nil -- a teleport cancels a smooth move (assumption)
        table.insert(W.log, { op = "pos", g = guid, x = o.at.x, z = o.at.z })
    end
    o.setPositionSmooth = function(p)
        o.target = { x = p.x or p[1], y = p.y or p[2], z = p.z or p[3] }
        table.insert(W.log, { op = "smooth", g = guid, x = o.target.x, z = o.target.z })
    end
    o.getPosition = function()
        return o.at
    end
    o.isSmoothMoving = function()
        return o.target ~= nil
    end
    o.setLock = function(v)
        o.locked = v
    end
    o.getLock = function()
        return o.locked
    end
    o.isDestroyed = function()
        return false
    end
    o.getGMNotes = function()
        return "origin:20,1.1,-17"
    end
    o.setRotation = function() end
    W.objs[guid] = o
    return o
end
local function land(guid)
    local o = W.objs[guid]
    if o.target then
        o.at = o.target
        o.target = nil
    end
end
local function drain(limit)
    for _ = 1, (limit or 5000) do
        local busy = false
        if _tts_mock.wait_time_pending() > 0 then
            _tts_mock.wait_time_step()
            busy = true
        end
        for g in pairs(W.objs) do
            land(g)
        end
        if _tts_mock.wait_settle() > 0 then
            busy = true
        end
        if not busy then
            return
        end
    end
    error("never drained")
end

local function near(a, b)
    return math.abs(a - b) < 1e-6
end
local function at_state(guid, uid)
    local o = W.objs[guid]
    local u = State.units[uid]
    local ux, uz = Movement.xz(u.position)
    return near(o.at.x, ux) and near(o.at.z, uz), string.format("phys (%s,%s) state (%s,%s)", o.at.x, o.at.z, ux, uz)
end

local PATH = { { 0, 1, 0 }, { 3, 1, 0 }, { 3, 1, 4 }, { 6, 1, 4 } }

-- Run every parked Wait.time (the glide), landing nothing.
local function run_glide()
    for _ = 1, 500 do
        if _tts_mock.wait_time_pending() == 0 then
            return
        end
        _tts_mock.wait_time_step()
    end
end

-- A curved G1, then two straight walks S2 (9,4) and S3 (12,4) queued; G1 run
-- out, S2 in flight. S98: a dequeued straight walk GLIDES now (no smooth
-- move), so "in flight" is S2's glide part-way between (6,4) and (9,4).
local function g1_s2_s3(o)
    State.add_test_unit({ unit_id = "u", guid = "g", position = { 0, 1, 0 } })
    Bridge.move_unit("u", { 6, 1, 4 }, PATH)
    Bridge.move_unit("u", { 9, 1, 4 }, nil)
    Bridge.move_unit("u", { 12, 1, 4 }, nil)
    for _ = 1, 500 do
        if o.at.x > 7 or _tts_mock.wait_time_pending() == 0 then
            break
        end
        _tts_mock.wait_time_step()
    end
    assert.is_true(o.at.x > 6 and o.at.x < 9 and near(o.at.z, 4), "PRECONDITION: S2 in flight")
    assert.is_true(Bridge.standee_in_motion("g"))
end

describe("S97 glide fix round 2", function()
    before_each(function()
        _tts_mock.snapshot()
        State.init()
        Bridge._path_walk_gen = {}
        Bridge._standee_walks = {}
        _tts_mock.wait_time_defer(true)
        world()
    end)
    after_each(function()
        _tts_mock.restore()
    end)

    -- N1: a straight walk taken off the queue asks the engine first.
    it("N1a (Q1b). Undo while a dequeued straight lands: the standee ends where State has it", function()
        local o = standee("g", { 6, 1, 4 })
        g1_s2_s3(o)
        State.units.u.position = { 9, 1, 4 } -- Undo of S3
        o.setPositionSmooth(State.units.u.position)
        drain()
        local ok, msg = at_state("g", "u")
        assert.is_true(ok, msg)
        assert.is_false(o.locked)
        assert.is_nil(Bridge._standee_walks.g)
    end)

    it("N1b (Q2b). a push while a dequeued straight lands: the standee ends where State has it", function()
        local o = standee("g", { 6, 1, 4 })
        g1_s2_s3(o)
        State.units.u.position = { 14, 1, 9 }
        o.setPositionSmooth({ 14, 1, 9 })
        drain()
        local ok, msg = at_state("g", "u")
        assert.is_true(ok, msg)
        assert.is_false(o.locked)
    end)

    it("N1c (Q3b). defeat while a dequeued straight lands: the standee is never pulled out of the tray", function()
        local o = standee("g", { 6, 1, 4 })
        g1_s2_s3(o)
        Bridge.return_standee_to_origin("g")
        State.units.u = nil
        drain()
        assert.is_true(near(o.at.x, 20) and near(o.at.z, -17), "phys " .. o.at.x .. "," .. o.at.z)
        assert.is_false(o.locked)
        assert.is_nil(Bridge._standee_walks.g)
    end)

    it("N1d. undisturbed, the same queue still plays every walk to the end", function()
        local o = standee("g", { 6, 1, 4 })
        g1_s2_s3(o)
        drain()
        assert.is_true(near(o.at.x, 12) and near(o.at.z, 4))
        assert.is_nil(Bridge._standee_walks.g)
    end)

    -- N3: the hand-over and the reload.
    it("N3a (Q4). Bridge.settle_standee_walks: a walker settles on State, unlocked, queue dropped", function()
        local o = standee("g", { 6, 1, 4 })
        State.add_test_unit({ unit_id = "u", guid = "g", position = { 0, 1, 0 } })
        Bridge.move_unit("u", { 6, 1, 4 }, PATH)
        _tts_mock.wait_time_step()
        _tts_mock.wait_time_step()
        _tts_mock.wait_time_step()
        Bridge.move_unit("u", { 9, 1, 4 }, nil)
        assert.is_true(o.locked, "PRECONDITION: mid-glide")
        Bridge.settle_standee_walks()
        assert.is_true(near(o.at.x, 9) and near(o.at.z, 4), "phys " .. o.at.x .. "," .. o.at.z)
        assert.is_false(o.locked)
        assert.is_nil(Bridge._standee_walks.g)
        Bridge.reset_session_caches()
        drain()
        assert.is_true(near(o.at.x, 9) and near(o.at.z, 4), "nothing moves it again")
        assert.is_false(o.locked)
    end)

    it("N3b. Bridge.reconcile_unit_standees: a standee reloaded mid-route goes to its unit, unlocked", function()
        local o = standee("g", { 0.72, 1.1, 0 }, true)
        State.add_test_unit({ unit_id = "u", guid = "g", position = { 9, 1.2, 4 } })
        Bridge.reconcile_unit_standees()
        assert.is_true(near(o.at.x, 9) and near(o.at.z, 4), "phys " .. o.at.x .. "," .. o.at.z)
        assert.is_near(1.2, o.at.y, 1e-9)
        assert.is_false(o.locked)
    end)

    it("N3c. reconcile leaves a standee within 0.1 inch of its unit untouched (still unlocks it)", function()
        local o = standee("g", { 9.05, 1.1, 4.05 }, true)
        State.add_test_unit({ unit_id = "u", guid = "g", position = { 9, 1.1, 4 } })
        Bridge.reconcile_unit_standees()
        assert.are.equal(0, #W.log, "no write")
        assert.is_false(o.locked)
        local o2 = standee("h", { 9.2, 1.1, 4 })
        State.add_test_unit({ unit_id = "v", guid = "h", position = { 9, 1.1, 4 } })
        Bridge.reconcile_unit_standees()
        assert.is_true(near(o2.at.x, 9), "0.2 inch off is moved")
    end)

    it("N3d. reconcile clamps y into [1.1, 1.6] and skips a standee a walk is animating", function()
        local o = standee("g", { 0, 3, 0 })
        State.add_test_unit({ unit_id = "u", guid = "g", position = { 5, 2.8, 5 } })
        Bridge.reconcile_unit_standees()
        assert.is_near(1.6, o.at.y, 1e-9)
        local o2 = standee("h", { 6, 1, 4 })
        State.add_test_unit({ unit_id = "v", guid = "h", position = { 0, 1, 0 } })
        Bridge.move_unit("v", { 6, 1, 4 }, PATH)
        local x_before = o2.at.x
        Bridge.reconcile_unit_standees()
        assert.are.equal(x_before, o2.at.x, "a live glide is left alone")
    end)

    -- N2: the y band.
    it("N2a (Y1). a unit on terrain (y 1.2) moved along a curve ends at y 1.2 and glides at 1.2", function()
        local o = standee("g", { 0, 1.2, 0 })
        State.add_test_unit({ unit_id = "u", guid = "g", position = { 0, 1.2, 0 } })
        local ys = {}
        local real = o.setPosition
        o.setPosition = function(p)
            table.insert(ys, p.y or p[2])
            real(p)
        end
        Bridge.move_unit("u", { 6, 1.2, 4 }, { { 0, 1.2, 0 }, { 3, 1.2, 0 }, { 3, 1.2, 4 }, { 6, 1.2, 4 } })
        drain()
        assert.is_near(1.2, o.at.y, 1e-9)
        for _, y in ipairs(ys) do
            assert.is_near(1.2, y, 1e-9)
        end
    end)

    it("N2b. a lift-height release lands from at most 1.6; a low y is raised to 1.1; x and z exact", function()
        local o = standee("g", { 0, 2.7, 0 })
        State.add_test_unit({ unit_id = "u", guid = "g", position = { 0, 2.7, 0 } })
        Bridge.move_unit("u", { 6.25, 2.7, 4.5 }, { { 0, 2.7, 0 }, { 3, 2.7, 0 }, { 3, 2.7, 4 }, { 6.25, 2.7, 4.5 } })
        drain()
        assert.is_near(1.6, o.at.y, 1e-9)
        assert.are.equal(6.25, o.at.x)
        assert.are.equal(4.5, o.at.z)
        local o2 = standee("h", { 0, 0.9, 0 })
        State.add_test_unit({ unit_id = "v", guid = "h", position = { 0, 0.9, 0 } })
        Bridge.move_unit("v", { 6, 0.9, 4 }, { { 0, 0.9, 0 }, { 3, 0.9, 0 }, { 3, 0.9, 4 }, { 6, 0.9, 4 } })
        drain()
        assert.is_near(1.1, o2.at.y, 1e-9)
    end)

    -- Item 4: the queued start. S98: the straight move glides, so its
    -- Wait.condition hand-off is gone; the start of the walk queued behind it
    -- now runs from inside the straight glide's last tick, under its pcall.
    it("Q7. a throw starting a walk queued behind a straight move unlocks, settles, and frees the standee", function()
        local o = standee("g", { 6, 1, 4 })
        State.add_test_unit({ unit_id = "u", guid = "g", position = { 0, 1, 0 } })
        Bridge.move_unit("u", { 6, 1, 4 }, PATH)
        Bridge.move_unit("u", { 9, 1, 4 }, nil)
        Bridge.move_unit("u", { 11, 1, 4 }, { { 9, 1, 4 }, { 10, 1, 5 }, { 11, 1, 4 } })
        for _ = 1, 500 do
            if o.at.x > 7 then
                break
            end
            _tts_mock.wait_time_step()
        end
        assert.is_true(o.at.x > 6 and o.at.x < 9, "PRECONDITION: the straight move in flight")
        local real = Movement.xyz
        Movement.xyz = function()
            error("boom")
        end
        local ok = pcall(run_glide)
        Movement.xyz = real
        assert.is_true(ok, "the throw did not escape")
        assert.is_nil(Bridge._standee_walks.g, "the walker is freed")
        assert.is_false(Bridge.standee_in_motion("g"))
        assert.is_false(o.locked)
        drain()
        local ok2, msg = at_state("g", "u")
        assert.is_true(ok2, msg)
        -- and the next move animates again, not queued forever
        Bridge.move_unit("u", { 12, 1, 4 }, nil)
        assert.is_true(Bridge.standee_in_motion("g"))
        drain()
        assert.are.equal(12, o.at.x)
    end)
end)
