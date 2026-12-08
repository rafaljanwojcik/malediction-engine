-- S97: a curved move's standee GLIDES along the solver's route at a constant
-- pace (Bridge.move_standee_along), instead of one eased setPositionSmooth per
-- waypoint that stopped and started at every corner. It is put back on the
-- origin, holds there for a short pause, then moves. A walk of the same
-- standee that arrives meanwhile QUEUES behind it; the engine moving the unit
-- by any other means (Undo, push, defeat) stops it. Fix round: unit standees
-- always end unlocked, the death position reads State while a walk animates,
-- the tunables are clamped, and a throw still ends on final, unlocked.
--
-- S98 (owner: "1.5s always", "every move"): the pace is no longer 8 in/s capped
-- at 2.5 s -- every glide's motion takes PATH_GLIDE_DURATION_S (1.5 s), and a
-- straight / nil-path move glides too (no setPositionSmooth). Tick k is
-- written (k - 1) ticks into the motion, so the first tick after the pause is
-- on the origin and the standee is on final exactly 1.5 s after the pause.
-- The examples below that pinned the old pace or the old straight move were
-- re-pinned to that; spec/s98_glide_duration_spec.lua owns the new timing.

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

local EPS = 1e-6

-- A world of one recorded standee per GUID: every setPosition /
-- setPositionSmooth / setLock call, in order, in one log.
local function recorder(opts)
    opts = opts or {}
    local rec = { log = {}, locked = opts.locked or false, missing = false, fetches = 0 }
    local objs = {}
    _G.getObjectFromGUID = function(guid)
        rec.fetches = rec.fetches + 1
        if rec.missing then
            return nil
        end
        if not objs[guid] then
            local o = _tts_mock.make_object({ guid = guid })
            o.setPosition = function(p)
                table.insert(rec.log, { op = "pos", guid = guid, x = p.x or p[1], y = p.y or p[2], z = p.z or p[3] })
            end
            o.setPositionSmooth = function(p)
                table.insert(rec.log, { op = "smooth", guid = guid, x = p.x or p[1], y = p.y or p[2], z = p.z or p[3] })
            end
            o.getLock = function()
                return rec.locked
            end
            o.setLock = function(v)
                rec.locked = v
                table.insert(rec.log, { op = "lock", guid = guid, v = v })
            end
            o.isDestroyed = function()
                return false
            end
            o.isSmoothMoving = function()
                return rec.moving == true
            end
            objs[guid] = o
        end
        return objs[guid]
    end
    function rec.ops(op)
        local out = {}
        for _, c in ipairs(rec.log) do
            if c.op == op then
                table.insert(out, c)
            end
        end
        return out
    end
    return rec
end

-- The arc length along `path` of a point that lies on it.
local function arc_of(path, p)
    local acc = 0
    for i = 1, #path - 1 do
        local ax, az = path[i][1], path[i][3]
        local bx, bz = path[i + 1][1], path[i + 1][3]
        local dx, dz = bx - ax, bz - az
        local len = math.sqrt(dx * dx + dz * dz)
        local t = ((p.x - ax) * dx + (p.z - az) * dz) / (len * len)
        if t >= -EPS and t <= 1 + EPS then
            local qx, qz = ax + t * dx, az + t * dz
            if math.abs(qx - p.x) < 1e-6 and math.abs(qz - p.z) < 1e-6 then
                return acc + t * len
            end
        end
        acc = acc + len
    end
    error("point (" .. p.x .. ", " .. p.z .. ") is not on the path")
end

-- Step every parked Wait.time until none is left (bounded).
local function run_out()
    for _ = 1, 500 do
        if _tts_mock.wait_time_pending() == 0 then
            return
        end
        _tts_mock.wait_time_step()
    end
    error("the glide never finished")
end

-- 3 + 4 + 3 = 10 inches, two corners.
local PATH = { { 0, 1, 0 }, { 3, 1, 0 }, { 3, 1, 4 }, { 6, 1, 4 } }
local FINAL = { x = 6, y = 1, z = 4 }
-- the next move on from FINAL: 2 * sqrt(8) inches, one corner
local PATH2 = { { 6, 1, 4 }, { 4, 1, 6 }, { 6, 1, 8 } }
local FINAL2 = { x = 6, y = 1, z = 8 }

local function unit_at(pos)
    State.add_test_unit({ unit_id = "u", guid = "g", position = { pos[1], pos[2], pos[3] } })
end

describe("S97: the constant-pace glide along a move's route", function()
    before_each(function()
        _tts_mock.snapshot()
        State.init()
        Bridge._path_walk_gen = {}
        Bridge._standee_walks = {}
        _tts_mock.wait_time_defer(true)
    end)
    after_each(function()
        _tts_mock.restore()
    end)

    it("GL0. the tunables carry the owner's defaults", function()
        assert.are.equal(1.5, Bridge.PATH_GLIDE_DURATION_S) -- S98: was 8 in/s, max 2.5 s
        assert.are.equal(0.35, Bridge.PATH_GLIDE_START_PAUSE_S)
        assert.are.equal(1.1, Bridge.PATH_GLIDE_TABLE_Y)
        assert.are.equal(1.6, Bridge.PATH_GLIDE_MAX_Y)
        assert.is_true(Bridge.PATH_GLIDE_TICK_S > 0 and Bridge.PATH_GLIDE_TICK_S <= 0.05)
    end)

    it("GL1. the standee is put on the origin at once, locked, and holds there for the pause", function()
        local rec = recorder()
        unit_at({ 6, 1, 4 })
        Bridge.move_standee_along("g", FINAL, PATH)
        local pos = rec.ops("pos")
        assert.are.equal(1, #pos, "only the snap to the origin before the pause")
        assert.are.equal(0, pos[1].x)
        assert.are.equal(0, pos[1].z)
        assert.are.equal(1.1, pos[1].y, "y 1 raised into the [1.1, 1.6] band")
        assert.is_true(rec.locked, "locked for the glide")
        assert.is_true(Bridge.standee_in_motion("g"))
        assert.are.equal(0, #rec.ops("smooth"), "no eased leg at all")
        assert.are.equal(1, _tts_mock.wait_time_pending(), "exactly one pending wait: the pause")
        assert.is_near(0.35, _tts_mock.wait_time_seconds(1), EPS)
        _tts_mock.wait_time_step()
        pos = rec.ops("pos")
        assert.are.equal(1, #pos, "S98: the pause ends ON the origin (elapsed 0): no write")
        _tts_mock.wait_time_step()
        pos = rec.ops("pos")
        assert.are.equal(2, #pos)
        assert.is_true(arc_of(PATH, pos[2]) > 0, "it moves off the origin only after the pause")
    end)

    it("GL2. constant arc length per tick, through the corners, unlocked, then exactly final", function()
        local rec = recorder()
        unit_at({ 6, 1, 4 })
        Bridge.move_standee_along("g", FINAL, PATH)
        _tts_mock.wait_time_step() -- the pause
        local tick = Bridge.PATH_GLIDE_TICK_S
        while _tts_mock.wait_time_pending() > 0 do
            assert.is_near(tick, _tts_mock.wait_time_seconds(1), EPS)
            _tts_mock.wait_time_step()
        end
        local pos = rec.ops("pos")
        local step = 10 / Bridge.PATH_GLIDE_DURATION_S * tick -- S98: length / 1.5 s
        local last = pos[#pos]
        assert.are.equal(6, last.x, "the last write is final")
        assert.are.equal(1.1, last.y)
        assert.are.equal(4, last.z)
        assert.is_near(0, arc_of(PATH, pos[1]), EPS)
        for i = 2, #pos - 1 do
            assert.is_near(step * (i - 1), arc_of(PATH, pos[i]), 1e-6, "tick " .. (i - 1) .. " is on pace")
            assert.are.equal(1.1, pos[i].y, "y held at the start height, in the band")
        end
        local before = arc_of(PATH, pos[#pos - 1])
        assert.is_true(10 - before > 0 and 10 - before <= step + EPS)
        assert.are.equal(math.ceil(1.5 / tick - EPS), #pos - 1, "1.5 s of ticks")
        -- MAJOR-3 insurance: UNLOCK first, then the final write
        assert.is_false(rec.locked)
        assert.are.equal("pos", rec.log[#rec.log].op)
        assert.are.equal("lock", rec.log[#rec.log - 1].op)
        assert.is_false(rec.log[#rec.log - 1].v)
        assert.is_false(Bridge.standee_in_motion("g"))
    end)

    it("GL3. a unit standee ends UNLOCKED even if it was locked before (a reload mid-glide)", function()
        local rec = recorder({ locked = true })
        unit_at({ 6, 1, 4 })
        Bridge.move_standee_along("g", FINAL, PATH)
        run_out()
        assert.is_false(rec.locked)
    end)

    it("GL3b. a straight (nil-path) move of a standee left locked glides and ends unlocked", function()
        local rec = recorder({ locked = true })
        unit_at({ 6, 1, 4 })
        Bridge.move_standee_along("g", FINAL, nil) -- S98: the chord glides too
        run_out()
        assert.is_false(rec.locked)
        assert.are.equal(0, #rec.ops("smooth"))
        assert.are.equal("pos", rec.log[#rec.log].op)
        assert.are.equal(6, rec.log[#rec.log].x)
    end)

    it("GL4. S98: a long route takes the same 1.5 s (its speed is raised), not longer", function()
        local rec = recorder()
        local long = { { 0, 1, 0 }, { 20, 1, 0 }, { 20, 1, 20 } } -- 40 inches
        State.add_test_unit({ unit_id = "u", guid = "g", position = { 20, 1, 20 } })
        Bridge.move_standee_along("g", { x = 20, y = 1, z = 20 }, long)
        run_out()
        local pos = rec.ops("pos")
        local tick = Bridge.PATH_GLIDE_TICK_S
        local step = 40 / 1.5 * tick
        assert.is_near(step, arc_of(long, pos[3]) - arc_of(long, pos[2]), 1e-6)
        assert.is_near(step, arc_of(long, pos[2]), 1e-6)
        assert.are.equal(math.ceil(1.5 / tick - EPS), #pos - 1, "1.5 s of ticks, not 5")
    end)

    it("GL4b. MINOR-5 / N2: a lifted release height is not the glide height; at most 1.6 is", function()
        local rec = recorder()
        local lifted = { { 0, 2.6, 0 }, { 3, 2.6, 0 }, { 3, 2.6, 4 }, { 6, 2.6, 4 } }
        State.add_test_unit({ unit_id = "u", guid = "g", position = { 6, 2.6, 4 } })
        Bridge.move_standee_along("g", { x = 6, y = 2.6, z = 4 }, lifted)
        run_out()
        for _, p in ipairs(rec.ops("pos")) do
            assert.are.equal(1.6, p.y)
        end
    end)

    -- S98: the queued straight move now GLIDES on from the first glide's end.
    local CHAIN = { { 0, 1, 0 }, { 3, 1, 0 }, { 3, 1, 4 }, { 6, 1, 4 }, { 9, 1, 4 } }

    it("GL5. a straight walk during a glide QUEUES: the glide runs to its end, then glides on", function()
        local rec = recorder()
        unit_at({ 6, 1, 4 })
        Bridge.move_standee_along("g", FINAL, PATH)
        _tts_mock.wait_time_step() -- pause
        _tts_mock.wait_time_step() -- one more tick
        State.units.u.position = { 9, 1, 4 } -- the engine writes first, as every emitter does
        Bridge.move_standee_along("g", { x = 9, y = 1, z = 4 }, nil)
        local n = #rec.ops("pos")
        _tts_mock.wait_time_step()
        assert.is_true(arc_of(PATH, rec.ops("pos")[n + 1]) < 10, "the straight move waits")
        run_out()
        local pos = rec.ops("pos")
        local reached = false
        local prev = -1
        for _, p in ipairs(pos) do
            local a = arc_of(CHAIN, p) -- every write is on the glide, then the leg on (throws if not)
            assert.is_true(a >= prev - EPS, "never back")
            prev = a
            reached = reached or (p.x == 6 and p.z == 4)
        end
        assert.is_true(reached, "the glide reached its own end")
        assert.are.equal(9, pos[#pos].x)
        assert.are.equal(0, #rec.ops("smooth"))
        assert.is_false(rec.locked)
    end)

    it("GL6. a walk queued DURING the pause waits for the whole glide too", function()
        local rec = recorder()
        unit_at({ 6, 1, 4 })
        Bridge.move_standee_along("g", FINAL, PATH)
        State.units.u.position = { 9, 1, 4 }
        Bridge.move_standee_along("g", { x = 9, y = 1, z = 4 }, nil)
        run_out()
        local pos = rec.ops("pos")
        assert.is_true(#pos > 10, "the glide ran")
        local reached = false
        for _, p in ipairs(pos) do
            arc_of(CHAIN, p)
            reached = reached or (p.x == 6 and p.z == 4)
        end
        assert.is_true(reached, "the whole first glide ran before the second")
        assert.are.equal(9, pos[#pos].x, "S98: then the straight move glided on")
        assert.are.equal(0, #rec.ops("smooth"))
        assert.is_false(rec.locked)
    end)

    it("GL7. two curved walks back to back: never off both routes, the second starts where the first ended", function()
        local rec = recorder()
        unit_at({ 6, 1, 4 })
        Bridge.move_standee_along("g", FINAL, PATH)
        _tts_mock.wait_time_step()
        _tts_mock.wait_time_step()
        State.units.u.position = { 6, 1, 8 }
        Bridge.move_standee_along("g", FINAL2, PATH2)
        local pauses = 0
        for _ = 1, 500 do
            if _tts_mock.wait_time_pending() == 0 then
                break
            end
            if math.abs(_tts_mock.wait_time_seconds(1) - Bridge.PATH_GLIDE_TICK_S) > EPS then
                pauses = pauses + 1
            end
            _tts_mock.wait_time_step()
        end
        assert.are.equal(0, pauses, "no second start pause, no gap")
        local pos = rec.ops("pos")
        local phase, prev = 1, -1
        for k, p in ipairs(pos) do
            local ok1, a1 = pcall(arc_of, PATH, p)
            local ok2, a2 = pcall(arc_of, PATH2, p)
            assert.is_true(ok1 or ok2, "write " .. k .. " is on one of the two routes")
            if phase == 1 and not ok1 then
                phase, prev = 2, -1
            end
            local a = (phase == 1) and a1 or a2
            if phase == 2 and not ok2 then
                error("write " .. k .. " went back onto the first route")
            end
            assert.is_true(a >= prev - EPS, "write " .. k .. " advances")
            prev = a
        end
        assert.are.equal(2, phase, "the second route was walked")
        assert.are.equal(6, pos[#pos].x)
        assert.are.equal(8, pos[#pos].z)
        assert.are.equal(0, #rec.ops("smooth"))
        assert.is_false(rec.locked)
        assert.is_false(Bridge.standee_in_motion("g"))
    end)

    it("GL7b. a queued route whose first point is off the last end is joined from that end", function()
        local rec = recorder()
        unit_at({ 6, 1, 4 })
        Bridge.move_standee_along("g", FINAL, PATH)
        State.units.u.position = { 6, 1, 8 }
        Bridge.move_standee_along("g", FINAL2, { { 6.5, 1, 4 }, { 4, 1, 6 }, { 6, 1, 8 } })
        run_out()
        local pos = rec.ops("pos")
        local joined = { { 6, 1, 4 }, { 6.5, 1, 4 }, { 4, 1, 6 }, { 6, 1, 8 } }
        local seen_end, first_after = false, nil
        for _, p in ipairs(pos) do
            if seen_end then
                local a = arc_of(joined, p) -- throws if the second walk left the route
                first_after = first_after or a
            elseif p.x == 6 and p.z == 4 then
                seen_end = true
            end
        end
        assert.is_true(seen_end)
        -- one tick (of its OWN pace, S98: joined length / 1.5 s) from the last
        -- end, not one tick from the route's own start
        local joined_len = 0.5 + math.sqrt(2.5 * 2.5 + 4) + math.sqrt(8)
        assert.is_near(joined_len / 1.5 * Bridge.PATH_GLIDE_TICK_S, first_after, 1e-6)
    end)

    it("GL7c. a glide queued behind a queued straight move plays after it, all three in order", function()
        -- S98: the straight move glides too, so the old wait on isSmoothMoving
        -- between a straight move and the glide behind it is gone.
        local rec = recorder()
        unit_at({ 6, 1, 4 })
        Bridge.move_standee_along("g", FINAL, PATH)
        State.units.u.position = { 6, 1, 6 }
        Bridge.move_standee_along("g", { x = 6, y = 1, z = 6 }, nil)
        State.units.u.position = { 6, 1, 8 }
        Bridge.move_standee_along("g", FINAL2, { { 6, 1, 6 }, { 5, 1, 7 }, { 6, 1, 8 } })
        run_out()
        local all = { { 0, 1, 0 }, { 3, 1, 0 }, { 3, 1, 4 }, { 6, 1, 4 }, { 6, 1, 6 }, { 5, 1, 7 }, { 6, 1, 8 } }
        local prev = -1
        for _, p in ipairs(rec.ops("pos")) do
            local a = arc_of(all, p)
            assert.is_true(a >= prev - EPS, "in order, never back")
            prev = a
        end
        local pos = rec.ops("pos")
        assert.are.equal(6, pos[#pos].x)
        assert.are.equal(8, pos[#pos].z)
        assert.are.equal(0, #rec.ops("smooth"))
        assert.are.equal(0, _tts_mock.wait_pending(), "no Wait.condition left behind")
        assert.is_false(rec.locked)
    end)

    it("GL8. the engine moving the unit mid-glide stops it, standee to State's position", function()
        local rec = recorder()
        unit_at({ 6, 1, 4 })
        Bridge.move_standee_along("g", FINAL, PATH)
        _tts_mock.wait_time_step()
        _tts_mock.wait_time_step()
        local before = #rec.ops("pos")
        State.units.u.position = { 0, 1, 0 } -- what pop_undo writes
        run_out()
        assert.are.equal(before, #rec.ops("pos"), "no glide write after the engine moved it")
        local sm = rec.ops("smooth")
        assert.are.equal(1, #sm)
        assert.are.equal(0, sm[1].x)
        assert.are.equal(0, sm[1].z)
        assert.is_false(rec.locked)
        assert.is_false(Bridge.standee_in_motion("g"))
    end)

    it("GL8b. Undo with a walk queued: stop, sync to State, the queued walk is dropped", function()
        local rec = recorder()
        unit_at({ 6, 1, 4 })
        Bridge.move_standee_along("g", FINAL, PATH)
        _tts_mock.wait_time_step()
        State.units.u.position = { 6, 1, 8 }
        Bridge.move_standee_along("g", FINAL2, PATH2)
        _tts_mock.wait_time_step()
        local before = #rec.ops("pos")
        State.units.u.position = { 0, 1, 0 } -- Undo of both
        run_out()
        assert.are.equal(before, #rec.ops("pos"))
        local sm = rec.ops("smooth")
        assert.are.equal(1, #sm)
        assert.are.equal(0, sm[1].x)
        assert.is_false(rec.locked)
    end)

    it("GL9. the engine moving the unit during the PAUSE stops it before any movement", function()
        local rec = recorder()
        unit_at({ 6, 1, 4 })
        Bridge.move_standee_along("g", FINAL, PATH)
        State.units.u.position = { 5, 1, -1 }
        run_out()
        assert.are.equal(1, #rec.ops("pos"))
        local sm = rec.ops("smooth")
        assert.are.equal(1, #sm)
        assert.are.equal(5, sm[1].x)
        assert.are.equal(-1, sm[1].z)
        assert.is_false(rec.locked)
    end)

    it("GL10. a standee that goes missing mid-glide stops it silently", function()
        local rec = recorder()
        unit_at({ 6, 1, 4 })
        Bridge.move_standee_along("g", FINAL, PATH)
        _tts_mock.wait_time_step()
        local before = #rec.log
        rec.missing = true
        assert.has_no.errors(function()
            run_out()
        end)
        assert.are.equal(before, #rec.log)
        assert.is_false(Bridge.standee_in_motion("g"), "no walker left behind")
    end)

    it("GL11. the object is re-fetched by GUID every tick", function()
        local rec = recorder()
        unit_at({ 6, 1, 4 })
        Bridge.move_standee_along("g", FINAL, PATH)
        local f0 = rec.fetches
        _tts_mock.wait_time_step()
        local f1 = rec.fetches
        _tts_mock.wait_time_step()
        assert.is_true(f1 > f0 and rec.fetches > f1)
    end)

    it("GL12. S98: a 2-point path and a nil path GLIDE (no setPositionSmooth) and end on final", function()
        local rec = recorder()
        unit_at({ 6, 1, 4 })
        State.add_test_unit({ unit_id = "v", guid = "h", position = { 3, 1, 3 } })
        Bridge.move_standee_along("g", FINAL, { { 0, 1, 0 }, { 6, 1, 4 } })
        Bridge.move_standee_along("h", { x = 3, y = 1, z = 3 }, nil)
        assert.are.equal(2, _tts_mock.wait_time_pending(), "two pauses")
        run_out()
        assert.are.equal(0, #rec.ops("smooth"))
        local last_g, last_h = nil, nil
        for _, p in ipairs(rec.ops("pos")) do
            if p.guid == "g" then
                last_g = p
            else
                last_h = p
            end
        end
        assert.are.equal(6, last_g.x)
        assert.are.equal(3, last_h.x)
        assert.is_false(rec.locked)
    end)

    it("GL13. a TTS call that throws does not escape", function()
        recorder()
        unit_at({ 6, 1, 4 })
        local o = getObjectFromGUID("g")
        o.setLock = function()
            error("CLR NRE")
        end
        o.setPosition = function()
            error("CLR NRE")
        end
        assert.has_no.errors(function()
            Bridge.move_standee_along("g", FINAL, PATH)
            run_out()
        end)
    end)

    it("GL13b. MINOR-3: a throw inside a tick ends the walk on final, unlocked", function()
        local rec = recorder()
        unit_at({ 6, 1, 4 })
        Bridge.move_standee_along("g", FINAL, PATH)
        _tts_mock.wait_time_step()
        local real = Movement.xz
        Movement.xz = function()
            error("boom")
        end
        local ok = pcall(_tts_mock.wait_time_step)
        Movement.xz = real
        assert.is_true(ok, "the throw did not escape the tick")
        assert.is_false(rec.locked)
        local pos = rec.ops("pos")
        assert.are.equal(6, pos[#pos].x)
        assert.are.equal(4, pos[#pos].z)
        assert.are.equal(0, _tts_mock.wait_time_pending())
        assert.is_false(Bridge.standee_in_motion("g"))
    end)

    it("GL14. MINOR-2: a zero / negative / NaN tick or duration is clamped; the glide still ends", function()
        for _, bad in ipairs({ 0, -1, 0 / 0 }) do
            Bridge._standee_walks = {}
            local saved_t, saved_v = Bridge.PATH_GLIDE_TICK_S, Bridge.PATH_GLIDE_DURATION_S
            Bridge.PATH_GLIDE_TICK_S, Bridge.PATH_GLIDE_DURATION_S = bad, bad
            local rec = recorder()
            State.init()
            unit_at({ 6, 1, 4 })
            Bridge.move_standee_along("g", FINAL, PATH)
            local ok = pcall(run_out)
            Bridge.PATH_GLIDE_TICK_S, Bridge.PATH_GLIDE_DURATION_S = saved_t, saved_v
            assert.is_true(ok, "glide finished with " .. tostring(bad))
            local pos = rec.ops("pos")
            assert.are.equal(6, pos[#pos].x)
            assert.is_false(rec.locked)
        end
    end)

    it("GL14c. MINOR-2: a NaN duration alone is clamped (no NaN write), the tick left as it is", function()
        local saved = Bridge.PATH_GLIDE_DURATION_S
        Bridge.PATH_GLIDE_DURATION_S = 0 / 0
        local rec = recorder()
        unit_at({ 6, 1, 4 })
        Bridge.move_standee_along("g", FINAL, PATH)
        local ok = pcall(run_out)
        Bridge.PATH_GLIDE_DURATION_S = saved
        assert.is_true(ok)
        local pos = rec.ops("pos")
        for i = 2, #pos - 1 do
            assert.is_near(10 / 1.5 * Bridge.PATH_GLIDE_TICK_S * (i - 1), arc_of(PATH, pos[i]), 1e-6)
        end
    end)

    it("GL14b. MINOR-2: the hard tick ceiling ends on final, unlocked", function()
        local saved = Bridge.PATH_GLIDE_MAX_TICKS
        Bridge.PATH_GLIDE_MAX_TICKS = 3
        local rec = recorder()
        unit_at({ 6, 1, 4 })
        Bridge.move_standee_along("g", FINAL, PATH)
        run_out()
        Bridge.PATH_GLIDE_MAX_TICKS = saved
        local pos = rec.ops("pos")
        -- S98: tick 1 (elapsed 0) writes nothing, so: origin, tick 2, final
        assert.are.equal(3, #pos, "origin, one tick, then final at the ceiling")
        assert.are.equal(6, pos[3].x)
        assert.are.equal(4, pos[3].z)
        assert.is_false(rec.locked)
    end)

    it("GL15. a session reset drops the walker; the running glide stops, unlocked", function()
        local rec = recorder()
        unit_at({ 6, 1, 4 })
        Bridge.move_standee_along("g", FINAL, PATH)
        _tts_mock.wait_time_step()
        local before = #rec.ops("pos")
        Bridge._standee_walks = {} -- what Bridge.reset_session_caches does
        run_out()
        assert.are.equal(before, #rec.ops("pos"))
        assert.is_false(rec.locked)
    end)

    it("GL16. MAJOR-2: Bridge.unlock_unit_standees unlocks every bound standee", function()
        local rec = recorder({ locked = true })
        unit_at({ 6, 1, 4 })
        Bridge.unlock_unit_standees()
        assert.is_false(rec.locked)
    end)

    it("GL17. MAJOR-2: a standee bagged by the defeat fallback is unlocked BEFORE it goes in", function()
        local rec = recorder({ locked = true })
        local standee = getObjectFromGUID("g")
        standee.getGMNotes = function()
            return "" -- no origin: the miniature-pool fallback
        end
        local locked_when_bagged = nil
        local pool = _tts_mock.make_object({ guid = "pool" })
        pool.putObject = function()
            locked_when_bagged = rec.locked
        end
        local saved = Config.GUIDS.miniature_pool
        Config.GUIDS.miniature_pool = "pool"
        local real = _G.getObjectFromGUID
        _G.getObjectFromGUID = function(guid)
            if guid == "pool" then
                return pool
            end
            return real(guid)
        end
        Bridge.return_standee_to_origin("g")
        Config.GUIDS.miniature_pool = saved
        assert.is_false(locked_when_bagged)
    end)
end)

-- The reviewer's probe (MAJOR-1): a relic carrier defeated in the same frame as
-- its curved, human-dropped move. The standee is physically at the drop point;
-- the glide snaps it back to the origin; the husk must still land where the
-- unit died.
describe("S97 MAJOR-1: a death position read while a walk animates is the engine's", function()
    local here, husk_at
    before_each(function()
        _tts_mock.snapshot()
        State.init()
        Bridge._path_walk_gen = {}
        Bridge._standee_walks = {}
        here = { x = 4, y = 1, z = 0 } -- a human drop: ALREADY at the destination
        local obj = _tts_mock.make_object({ guid = "g" })
        obj.getPosition = function()
            return here
        end
        obj.setPosition = function(p)
            here = { x = p.x or p[1], y = p.y or p[2], z = p.z or p[3] }
        end
        obj.setPositionSmooth = function() end -- starts next frame in TTS
        obj.isDestroyed = function()
            return false
        end
        _G.getObjectFromGUID = function(guid)
            return guid == "g" and obj or nil
        end
        husk_at = nil
        Endgame.spawn_husk = function(pos)
            husk_at = pos
            return "h1"
        end
        _tts_mock.wait_time_defer(true) -- TTS: Wait.time is async
    end)
    after_each(function()
        _tts_mock.restore()
    end)

    local CURVE = { { 0, 1, 0 }, { 1, 1, 2 }, { 3, 1, 2 }, { 4, 1, 0 } }

    it("DP1. Combat.lose_relic_on_defeat: the husk lands on the drop point", function()
        State.add_test_unit({ unit_id = "u", guid = "g", owner = "player1", position = { 0, 1, 0 } })
        State.units.u.attachments = { "Boots of Celerity" }
        Bridge.move_unit("u", { 4, 1, 0 }, CURVE)
        assert.are.equal(0, here.x, "PRECONDITION: the glide put the standee back on the origin")
        pcall(Combat.lose_relic_on_defeat, "u", State.units.u, nil)
        assert.is_truthy(husk_at, "a husk was spawned")
        assert.is_near(4, husk_at[1], 1e-6)
        assert.is_near(0, husk_at[3], 1e-6)
    end)

    it("DP1b. with no walk running the standee's physical spot is still read (unchanged)", function()
        State.add_test_unit({ unit_id = "u", guid = "g", owner = "player1", position = { 0, 1, 0 } })
        State.units.u.attachments = { "Boots of Celerity" }
        here = { x = 2, y = 1, z = 1 }
        pcall(Combat.lose_relic_on_defeat, "u", State.units.u, nil)
        assert.is_near(2, husk_at[1], 1e-6)
        assert.is_near(1, husk_at[3], 1e-6)
    end)

    it("DP2. Everlasting Heart: the husk lands on the drop point", function()
        local saved_db = CARD_DB
        CARD_DB = CARD_DB or {}
        CARD_DB["Warrior"] = CARD_DB["Warrior"] or { card_type = "unit", rank = "elite", echo_cost = 4 }
        State.add_test_unit({
            unit_id = "u",
            guid = "g",
            owner = "player1",
            card_name = "Warrior",
            position = { 0, 1, 0 },
        })
        State.units.u.attachments = { "Everlasting Heart" }
        Bridge.move_unit("u", { 4, 1, 0 }, CURVE)
        assert.are.equal(0, here.x, "PRECONDITION: the glide put the standee back on the origin")
        -- S220: the carrier's defeat is Combat.process_defeat (its husk is the
        -- sweep's lose_relic_on_defeat); before S220 the Heart's own handler.
        State.units.u.health = 0
        pcall(Combat.process_defeat, "u", nil, function() end)
        CARD_DB = saved_db
        assert.is_truthy(husk_at, "a husk was spawned")
        assert.is_near(4, husk_at[1], 1e-6)
        assert.is_near(0, husk_at[3], 1e-6)
    end)
end)
