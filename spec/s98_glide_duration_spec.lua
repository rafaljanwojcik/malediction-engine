-- S98 (owner, after the trailer): "the glide animation is too fast. It should
-- execute over span of 1.5s always" -- and, asked whether that includes
-- straight moves: "every move".
--
--   * Every unit move (Bridge.move_standee_along) is a tick-driven glide whose
--     motion takes PATH_GLIDE_DURATION_S (1.5 s) after the 0.35 s start pause,
--     whatever its length: speed = route length / duration. A 2-point path
--     glides too; a nil / 1-point path glides on the chord from where the
--     standee IS. A near-zero move needs no glide.
--   * A claimed standee (Bridge.claim_standee_for_card) FLIES to the deploy
--     point -- lift, carry, set down -- over STANDEE_CLAIM_FLIGHT_S (about
--     1 s) instead of appearing there. The claim's callback contract is
--     unchanged (fires at once, bound GUID); only the visual is animated.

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

local EPS = 1e-6

-- A world of recorded standees: every write is logged with the simulated
-- clock it happened at, and getPosition reports the last write.
local function world()
    local w = { log = {}, objs = {}, clock = 0 }
    function w.add(guid, at, opts)
        opts = opts or {}
        local o = _tts_mock.make_object({ guid = guid, type = "Custom_Model" })
        o.here = { x = at[1], y = at[2], z = at[3] }
        o.locked = opts.locked or false
        o.destroyed = false
        o.getName = function()
            return opts.name or "Citadel Crossbowman"
        end
        o.getGMNotes = function()
            return opts.gm_notes or ""
        end
        o.getPosition = function()
            if o.unreadable then
                error("stale wrapper")
            end
            return { x = o.here.x, y = o.here.y, z = o.here.z }
        end
        o.setPosition = function(p)
            o.here = { x = p.x or p[1], y = p.y or p[2], z = p.z or p[3] }
            table.insert(w.log, { op = "pos", guid = guid, t = w.clock, x = o.here.x, y = o.here.y, z = o.here.z })
        end
        o.setPositionSmooth = function(p)
            o.here = { x = p.x or p[1], y = p.y or p[2], z = p.z or p[3] }
            table.insert(w.log, { op = "smooth", guid = guid, t = w.clock, x = o.here.x, y = o.here.y, z = o.here.z })
        end
        o.setRotation = function(r)
            o.rot = r
        end
        o.getLock = function()
            return o.locked
        end
        o.setLock = function(v)
            o.locked = v
            table.insert(w.log, { op = "lock", guid = guid, t = w.clock, v = v })
        end
        o.isDestroyed = function()
            return o.destroyed
        end
        o.isSmoothMoving = function()
            return false
        end
        w.objs[guid] = o
        return o
    end
    _G.getObjectFromGUID = function(guid)
        local o = w.objs[guid]
        if o and o.missing then
            return nil
        end
        return o
    end
    _G.getAllObjects = function()
        local out = {}
        for _, o in pairs(w.objs) do
            table.insert(out, o)
        end
        return out
    end
    function w.ops(op, guid)
        local out = {}
        for _, c in ipairs(w.log) do
            if c.op == op and (guid == nil or c.guid == guid) then
                table.insert(out, c)
            end
        end
        return out
    end
    -- Let the next parked Wait.time elapse: the clock moves first, so a write
    -- made inside the callback is stamped with the time it happens at.
    function w.advance()
        local dt = _tts_mock.wait_time_seconds(1) or 0
        w.clock = w.clock + dt
        _tts_mock.wait_time_step()
    end
    function w.run_out()
        for _ = 1, 2000 do
            if _tts_mock.wait_time_pending() == 0 then
                return
            end
            w.advance()
        end
        error("the animation never finished")
    end
    return w
end

local function unit_at(uid, guid, pos)
    State.add_test_unit({ unit_id = uid, guid = guid, position = { pos[1], pos[2], pos[3] } })
end

-- The first write that reaches (x, z), or nil.
local function first_at(writes, x, z)
    for _, p in ipairs(writes) do
        if math.abs(p.x - x) < EPS and math.abs(p.z - z) < EPS then
            return p
        end
    end
    return nil
end

-- Distance of (p.x, p.z) from the segment a-b.
local function off_segment(p, a, b)
    local dx, dz = b[1] - a[1], b[2] - a[2]
    local len2 = dx * dx + dz * dz
    local t = len2 > 0 and (((p.x - a[1]) * dx + (p.z - a[2]) * dz) / len2) or 0
    t = math.max(0, math.min(1, t))
    local qx, qz = a[1] + t * dx, a[2] + t * dz
    return math.sqrt((p.x - qx) ^ 2 + (p.z - qz) ^ 2)
end

describe("S98: every unit move glides over 1.5 s", function()
    local w
    before_each(function()
        _tts_mock.snapshot()
        State.init()
        Bridge._path_walk_gen = {}
        Bridge._standee_walks = {}
        Bridge._standee_flights = {}
        _tts_mock.wait_time_defer(true)
        w = world()
    end)
    after_each(function()
        _tts_mock.restore()
    end)

    local function expected_end()
        return Bridge.PATH_GLIDE_START_PAUSE_S + Bridge.PATH_GLIDE_DURATION_S
    end

    it("D0. the duration replaces the pace: 1.5 s, the 0.35 s pause kept, no inches/s or max", function()
        assert.are.equal(1.5, Bridge.PATH_GLIDE_DURATION_S)
        assert.are.equal(0.35, Bridge.PATH_GLIDE_START_PAUSE_S)
        assert.is_nil(Bridge.PATH_GLIDE_INCHES_PER_S)
        assert.is_nil(Bridge.PATH_GLIDE_MAX_S)
    end)

    it("D1. a 2-inch straight move (2-point path) glides and lands on final after pause + 1.5 s", function()
        local o = w.add("g", { 0, 1.1, 0 })
        unit_at("u", "g", { 2, 1, 0 })
        Bridge.move_standee_along("g", { x = 2, y = 1, z = 0 }, { { 0, 1, 0 }, { 2, 1, 0 } })
        assert.are.equal(0, #w.ops("smooth"), "no eased setPositionSmooth any more")
        assert.is_true(o.locked, "locked for the glide")
        assert.is_true(Bridge.standee_in_motion("g"))
        assert.are.equal(1, _tts_mock.wait_time_pending())
        assert.is_near(0.35, _tts_mock.wait_time_seconds(1), EPS)
        w.run_out()
        local pos = w.ops("pos")
        local land = first_at(pos, 2, 0)
        assert.is_truthy(land, "it reached final")
        local tick = Bridge.PATH_GLIDE_TICK_S
        assert.is_true(math.abs(land.t - expected_end()) <= tick + EPS, "landed at " .. land.t)
        local moving = 0
        for _, p in ipairs(pos) do
            if p.t < land.t then
                assert.is_true(p.x < 2 - EPS, "not on final before the end (t " .. p.t .. ")")
                if p.x > EPS then
                    moving = moving + 1
                end
            end
        end
        assert.is_true(moving > 30, "it travelled in many small steps, not one jump (" .. moving .. ")")
        assert.are.equal(2, pos[#pos].x, "the last write is final")
        assert.is_false(o.locked)
        assert.is_false(Bridge.standee_in_motion("g"))
    end)

    it("D2. a 20-inch routed move takes the same 1.5 s, at a constant arc length per tick", function()
        local o = w.add("g", { 0, 1.1, 0 })
        unit_at("u", "g", { 10, 1, 10 })
        local route = { { 0, 1, 0 }, { 10, 1, 0 }, { 10, 1, 10 } }
        Bridge.move_standee_along("g", { x = 10, y = 1, z = 10 }, route)
        w.run_out()
        local pos = w.ops("pos")
        local land = first_at(pos, 10, 10)
        local tick = Bridge.PATH_GLIDE_TICK_S
        assert.is_truthy(land)
        assert.is_true(math.abs(land.t - expected_end()) <= tick + EPS, "landed at " .. land.t)
        -- the arc length of an on-route write: x on the first leg, 10 + z on the second
        local function arc(p)
            if math.abs(p.z) < EPS then
                return p.x
            end
            return 10 + p.z
        end
        local per_tick = 20 / 1.5 * tick
        for i = 3, #pos - 1 do
            assert.is_near(per_tick, arc(pos[i]) - arc(pos[i - 1]), 1e-6, "write " .. i .. " on pace")
        end
        assert.is_false(o.locked)
    end)

    it("D3. a nil path glides on the chord from where the standee is, with no snap", function()
        local o = w.add("g", { 1, 1.1, 1 })
        unit_at("u", "g", { 5, 1, 4 })
        Bridge.move_standee_along("g", { x = 5, y = 1, z = 4 }, nil)
        assert.are.equal(0, #w.ops("pos"), "nothing is snapped before the pause")
        assert.is_true(o.locked)
        w.run_out()
        local pos = w.ops("pos")
        local land = first_at(pos, 5, 4)
        assert.is_truthy(land)
        assert.is_true(math.abs(land.t - expected_end()) <= Bridge.PATH_GLIDE_TICK_S + EPS)
        for _, p in ipairs(pos) do
            assert.is_true(off_segment(p, { 1, 1 }, { 5, 4 }) < 1e-6, "every write is on the chord")
        end
        assert.is_true(#pos > 30)
        assert.is_false(o.locked)
    end)

    it("D3b. a 1-point path is the chord too", function()
        w.add("g", { 1, 1.1, 1 })
        unit_at("u", "g", { 5, 1, 4 })
        Bridge.move_standee_along("g", { x = 5, y = 1, z = 4 }, { { 5, 1, 4 } })
        w.run_out()
        local pos = w.ops("pos")
        assert.is_true(#pos > 30)
        for _, p in ipairs(pos) do
            assert.is_true(off_segment(p, { 1, 1 }, { 5, 4 }) < 1e-6)
        end
    end)

    it("D3c. a nil path whose standee position cannot be read falls back to one smooth move", function()
        local o = w.add("g", { 1, 1.1, 1 }, { locked = true })
        o.unreadable = true
        unit_at("u", "g", { 5, 1, 4 })
        Bridge.move_standee_along("g", { x = 5, y = 1, z = 4 }, nil)
        assert.are.equal(0, _tts_mock.wait_time_pending())
        local sm = w.ops("smooth")
        assert.are.equal(1, #sm)
        assert.are.equal(5, sm[1].x)
        assert.is_false(o.locked, "unlocked first")
        assert.is_false(Bridge.standee_in_motion("g"))
    end)

    it("D3d. a near-zero move needs no glide", function()
        local o = w.add("g", { 5, 1.1, 4 })
        unit_at("u", "g", { 5, 1, 4 })
        Bridge.move_standee_along("g", { x = 5.004, y = 1, z = 4 }, nil)
        assert.are.equal(0, _tts_mock.wait_time_pending(), "no pause, no ticks")
        assert.is_false(o.locked)
        assert.is_false(Bridge.standee_in_motion("g"))
        assert.is_true(#w.ops("pos") + #w.ops("smooth") <= 1)
    end)

    it("D4. the queue still chains: straight, chord and straight play in order, one pause only", function()
        local o = w.add("g", { 0, 1.1, 0 })
        unit_at("u", "g", { 4, 1, 0 })
        Bridge.move_standee_along("g", { x = 4, y = 1, z = 0 }, { { 0, 1, 0 }, { 4, 1, 0 } })
        w.advance() -- the pause
        w.advance()
        State.units.u.position = { 4, 1, 4 }
        Bridge.move_standee_along("g", { x = 4, y = 1, z = 4 }, nil)
        State.units.u.position = { 8, 1, 4 }
        Bridge.move_standee_along("g", { x = 8, y = 1, z = 4 }, { { 4, 1, 4 }, { 8, 1, 4 } })
        local pauses = 0
        for _ = 1, 2000 do
            if _tts_mock.wait_time_pending() == 0 then
                break
            end
            if math.abs(_tts_mock.wait_time_seconds(1) - Bridge.PATH_GLIDE_TICK_S) > EPS then
                pauses = pauses + 1
            end
            w.advance()
        end
        assert.are.equal(0, pauses, "no second start pause")
        local pos = w.ops("pos")
        local a, b = first_at(pos, 4, 0), first_at(pos, 4, 4)
        local c = pos[#pos]
        assert.is_truthy(a and b)
        assert.are.equal(8, c.x)
        assert.are.equal(4, c.z)
        local tick = Bridge.PATH_GLIDE_TICK_S
        assert.is_true(math.abs(a.t - 1.85) <= tick + EPS)
        assert.is_true(math.abs(b.t - 3.35) <= 2 * tick + EPS, "the queued chord took 1.5 s too: " .. b.t)
        assert.is_true(math.abs(c.t - 4.85) <= 3 * tick + EPS, c.t)
        for _, p in ipairs(pos) do
            if p.t > a.t and p.t < b.t then
                assert.is_true(off_segment(p, { 4, 0 }, { 4, 4 }) < 1e-6, "the chord leg started where A ended")
            end
        end
        assert.are.equal(0, #w.ops("smooth"))
        assert.is_false(o.locked)
        assert.is_false(Bridge.standee_in_motion("g"))
    end)

    it("D5. the engine moving the unit mid-glide still stops a straight move", function()
        local o = w.add("g", { 0, 1.1, 0 })
        unit_at("u", "g", { 4, 1, 0 })
        Bridge.move_standee_along("g", { x = 4, y = 1, z = 0 }, { { 0, 1, 0 }, { 4, 1, 0 } })
        for _ = 1, 6 do
            w.advance()
        end
        local before = #w.ops("pos")
        State.units.u.position = { 0, 1, 0 } -- Undo
        w.run_out()
        assert.are.equal(before, #w.ops("pos"), "no glide write after the engine moved it")
        local sm = w.ops("smooth")
        assert.are.equal(1, #sm)
        assert.are.equal(0, sm[1].x)
        assert.is_false(o.locked)
        assert.is_false(Bridge.standee_in_motion("g"))
    end)

    it("D6. a zero / negative / NaN duration is clamped back to 1.5 s", function()
        for _, bad in ipairs({ 0, -1, 0 / 0 }) do
            _tts_mock.wait_reset()
            _tts_mock.wait_time_defer(true)
            Bridge._standee_walks = {}
            State.init()
            w = world()
            w.add("g", { 0, 1.1, 0 })
            unit_at("u", "g", { 4, 1, 0 })
            local saved = Bridge.PATH_GLIDE_DURATION_S
            Bridge.PATH_GLIDE_DURATION_S = bad
            Bridge.move_standee_along("g", { x = 4, y = 1, z = 0 }, { { 0, 1, 0 }, { 4, 1, 0 } })
            local ok = pcall(w.run_out)
            Bridge.PATH_GLIDE_DURATION_S = saved
            assert.is_true(ok)
            local land = first_at(w.ops("pos"), 4, 0)
            assert.is_truthy(land)
            assert.is_true(math.abs(land.t - 1.85) <= Bridge.PATH_GLIDE_TICK_S + EPS, tostring(bad))
        end
    end)

    it("D7. Bridge.move_unit with no path (a bot's shift / charge) glides from the standee", function()
        w.add("g", { 0, 1.1, 0 })
        unit_at("u", "g", { 0, 1, 0 })
        Bridge.move_unit("u", { 3, 1, 0 })
        w.run_out()
        local pos = w.ops("pos")
        assert.is_true(#pos > 30)
        assert.are.equal(3, pos[#pos].x)
    end)
end)

describe("S98: a claimed standee flies to the deploy point", function()
    local w
    local TRAY = { -20, 1.1, 5 }
    local TARGET = { 4, 1.1, -6 }
    before_each(function()
        _tts_mock.snapshot()
        State.init()
        Events.reset()
        Bridge._standee_walks = {}
        Bridge._standee_flights = {}
        Bridge._claimed_standee_return = {}
        Bridge._pool_pending_slots = {}
        _tts_mock.wait_time_defer(true)
        w = world()
    end)
    after_each(function()
        _tts_mock.restore()
    end)

    local function claim(target, cb)
        Bridge.claim_standee_for_card("Citadel Crossbowman", "player1", target or TARGET, cb)
    end

    it("C1. the callback fires at once, bound; the standee flies ~1 s in an arc and rests unlocked", function()
        local o = w.add("cc01", TRAY)
        local got, seen_at, seen_moving = nil, nil, nil
        claim(TARGET, function(ok, guid, name)
            got = { ok, guid, name }
            seen_at = o.getPosition()
            seen_moving = Bridge.standee_in_motion(guid)
        end)
        assert.are.same({ true, "cc01", "Citadel Crossbowman" }, got, "the callback contract is unchanged")
        assert.is_near(TRAY[1], seen_at.x, EPS, "at the callback the standee has not appeared at the target")
        assert.is_true(seen_moving, "the flight counts as motion (death positions read State meanwhile)")
        assert.are.equal(0, o.rot and o.rot[2], "facing written at once")
        assert.is_true(o.locked, "locked while it flies")
        w.run_out()
        local pos = w.ops("pos", "cc01")
        -- (fix round: the flight now sets down VERTICALLY over the target, so
        -- the landing is the first write on the target at the target's height)
        local land = nil
        for _, p in ipairs(pos) do
            if not land and math.abs(p.x - TARGET[1]) < EPS and math.abs(p.z - TARGET[3]) < EPS then
                if math.abs(p.y - TARGET[2]) < EPS then
                    land = p
                end
            end
        end
        assert.is_truthy(land)
        local dur = Bridge.STANDEE_CLAIM_FLIGHT_S
        assert.is_true(dur >= 0.8 and dur <= 1.2, "about a second")
        assert.is_true(math.abs(land.t - dur) <= Bridge.PATH_GLIDE_TICK_S + EPS, "landed at " .. land.t)
        local top = 0
        for _, p in ipairs(pos) do
            top = math.max(top, p.y)
        end
        assert.is_true(top > 1.1 + 1.5, "it is lifted over the board (top y " .. top .. ")")
        local last = pos[#pos]
        assert.are.same({ TARGET[1], TARGET[2], TARGET[3] }, { last.x, last.y, last.z })
        assert.is_false(o.locked, "a unit standee rests unlocked")
        assert.are.equal("lock", w.log[#w.log - 1].op, "unlock comes right before the final write")
        assert.is_false(Bridge.standee_in_motion("cc01"))
        assert.are.same({ x = TRAY[1], y = TRAY[2], z = TRAY[3] }, Bridge._claimed_standee_return.cc01.position)
    end)

    it("C1b. the first ticks lift more than they carry, the last ones set down", function()
        w.add("cc01", TRAY)
        claim()
        w.run_out()
        local pos = w.ops("pos", "cc01")
        local p = pos[3]
        local carried = math.abs(p.x - TRAY[1]) + math.abs(p.z - TRAY[3])
        assert.is_true(p.y - TRAY[2] > carried, "lift first")
        local q = pos[#pos - 1]
        assert.is_true(math.abs(q.x - TARGET[1]) + math.abs(q.z - TARGET[3]) < 0.2, "over the target at the end")
    end)

    it("C2. a standee teleported by anyone else mid-flight ends the flight quietly, unlocked", function()
        local o = w.add("cc01", TRAY)
        claim()
        for _ = 1, 5 do
            w.advance()
        end
        o.setPosition({ 7, 1.1, 7 }) -- the bot re-picking the point
        local n = #w.ops("pos", "cc01")
        w.run_out()
        assert.are.equal(n, #w.ops("pos", "cc01"), "the flight wrote nothing more")
        assert.are.same({ x = 7, y = 1.1, z = 7 }, o.here)
        assert.is_false(o.locked)
        assert.is_false(Bridge.standee_in_motion("cc01"))
    end)

    it("C2b. the bot's re-pick INSIDE the callback (before any tick) wins too", function()
        local o = w.add("cc01", TRAY)
        claim(TARGET, function(_, guid)
            getObjectFromGUID(guid).setPosition({ 2, 1.1, -7 })
        end)
        w.run_out()
        assert.are.same({ x = 2, y = 1.1, z = -7 }, o.here)
        assert.is_false(o.locked)
    end)

    it("C3. a standee destroyed mid-flight ends it silently", function()
        local o = w.add("cc01", TRAY)
        claim()
        w.advance()
        o.destroyed = true
        local n = #w.log
        assert.has_no.errors(function()
            w.run_out()
        end)
        assert.are.equal(n, #w.log)
        assert.is_false(Bridge.standee_in_motion("cc01"))
    end)

    it("C4. a standee re-claimed mid-flight flies to the new point; the old flight stops", function()
        local o = w.add("cc01", TRAY)
        claim()
        for _ = 1, 5 do
            w.advance()
        end
        local t_reclaim = w.clock
        claim({ 9, 1.1, 9 })
        w.run_out()
        for _, p in ipairs(w.ops("pos", "cc01")) do
            if p.t > t_reclaim then
                assert.is_false(math.abs(p.x - TARGET[1]) < EPS and math.abs(p.z - TARGET[3]) < EPS)
            end
        end
        assert.are.same({ x = 9, y = 1.1, z = 9 }, o.here)
        assert.is_false(o.locked)
        assert.is_false(Bridge.standee_in_motion("cc01"))
    end)

    it("C5. a move of the bound unit mid-flight takes over: the glide owns the standee", function()
        local o = w.add("cc01", TRAY)
        claim()
        State.add_test_unit({ unit_id = "u", guid = "cc01", position = { TARGET[1], TARGET[2], TARGET[3] } })
        for _ = 1, 5 do
            w.advance()
        end
        local t_move = w.clock
        local from = { o.here.x, o.here.z }
        Bridge.move_unit("u", { 8, 1.1, -6 })
        w.run_out()
        local pos = w.ops("pos", "cc01")
        assert.are.equal(8, pos[#pos].x)
        assert.are.equal(-6, pos[#pos].z)
        assert.is_nil(first_at(pos, TARGET[1], TARGET[3]), "the flight never finished on its own target")
        -- the flight wrote nothing more (it is cancelled, not merely out-run
        -- once the glide's first write moves the standee): every later write
        -- is on the glide's chord from where the move found the standee
        for _, p in ipairs(pos) do
            if p.t >= t_move then
                assert.is_true(off_segment(p, from, { 8, -6 }) < 1e-6, "a flight write at t " .. p.t)
            end
        end
        assert.is_false(o.locked)
        assert.is_false(Bridge.standee_in_motion("cc01"))
    end)

    it("C6. STANDEE_CLAIM_FLIGHT_S = 0 keeps the old instant placement", function()
        local o = w.add("cc01", TRAY)
        local saved = Bridge.STANDEE_CLAIM_FLIGHT_S
        Bridge.STANDEE_CLAIM_FLIGHT_S = 0
        claim()
        Bridge.STANDEE_CLAIM_FLIGHT_S = saved
        assert.are.equal(0, _tts_mock.wait_time_pending())
        assert.are.same({ x = TARGET[1], y = TARGET[2], z = TARGET[3] }, o.here)
        assert.is_false(o.locked)
    end)

    it("C7. a release mid-flight stops the flight and sends the standee home", function()
        local o = w.add("cc01", TRAY)
        claim()
        for _ = 1, 4 do
            w.advance()
        end
        local n = #w.ops("pos", "cc01")
        assert.is_true(Bridge.release_claimed_standee("cc01"))
        w.run_out()
        assert.are.equal(n, #w.ops("pos", "cc01"))
        assert.are.same({ x = TRAY[1], y = TRAY[2], z = TRAY[3] }, o.here)
        assert.is_false(o.locked)
        assert.is_false(Bridge.standee_in_motion("cc01"))
    end)

    it("C7b. ... even when TTS has not started the smooth move home yet (it starts next frame)", function()
        local o = w.add("cc01", TRAY)
        claim()
        for _ = 1, 4 do
            w.advance()
        end
        local home = nil
        o.setPositionSmooth = function(p)
            home = p -- parked, not yet moving: getPosition still reads the flight's spot
        end
        local n = #w.ops("pos", "cc01")
        Bridge.release_claimed_standee("cc01")
        w.run_out()
        assert.is_truthy(home)
        assert.are.equal(n, #w.ops("pos", "cc01"), "the flight did not fight the release")
        assert.is_false(o.locked)
    end)

    it("C7c. the bot's unclaim (return_standee_to_origin) mid-flight stops the flight too", function()
        local o = w.add("cc01", TRAY, { gm_notes = "origin:-20,1.1,5" })
        claim()
        for _ = 1, 4 do
            w.advance()
        end
        local home = nil
        o.setPositionSmooth = function(p)
            home = p
        end
        local n = #w.ops("pos", "cc01")
        assert.is_true(Bridge.return_standee_to_origin("cc01"))
        w.run_out()
        assert.are.same({ -20, 1.1, 5 }, home)
        assert.are.equal(n, #w.ops("pos", "cc01"), "the flight did not fight the park")
        assert.is_false(o.locked)
    end)

    it("C8. a throw inside a flight tick lands it on the target, unlocked", function()
        local o = w.add("cc01", TRAY)
        claim()
        w.advance()
        local real = o.getPosition
        o.getPosition = function()
            error("CLR NRE")
        end
        assert.has_no.errors(function()
            w.run_out()
        end)
        o.getPosition = real
        assert.are.same({ x = TARGET[1], y = TARGET[2], z = TARGET[3] }, o.here)
        assert.is_false(o.locked)
        assert.is_false(Bridge.standee_in_motion("cc01"))
    end)

    it("C9. the hand-over to manual play lands a flight at once, unlocked", function()
        local o = w.add("cc01", TRAY)
        claim()
        w.advance()
        Bridge.settle_standee_walks()
        assert.are.same({ x = TARGET[1], y = TARGET[2], z = TARGET[3] }, o.here)
        assert.is_false(o.locked)
        local n = #w.ops("pos", "cc01")
        w.run_out()
        assert.are.equal(n, #w.ops("pos", "cc01"), "the flight moved nothing after the settle")
        assert.is_false(o.locked)
    end)

    it("C10. a session reset drops the flight; it stops, unlocked", function()
        local o = w.add("cc01", TRAY)
        claim()
        w.advance()
        local n = #w.ops("pos", "cc01")
        Bridge.reset_session_caches()
        w.run_out()
        assert.are.equal(n, #w.ops("pos", "cc01"))
        assert.is_false(o.locked)
    end)
end)

-- ============================================================
-- S98 fix round (review_bridge M1, m1-m5; review_drift 7)
-- ============================================================

describe("S98 fix round: a standee in motion", function()
    local w
    local TRAY = { -20, 1.1, 5 }
    local TARGET = { 4, 1.1, -6 }
    local saved_time
    before_each(function()
        _tts_mock.snapshot()
        saved_time = _G.Time
        State.init()
        Events.reset()
        Bridge._path_walk_gen = {}
        Bridge._standee_walks = {}
        Bridge._standee_flights = {}
        Bridge._claimed_standee_return = {}
        Bridge._pool_pending_slots = {}
        _tts_mock.wait_time_defer(true)
        w = world()
    end)
    after_each(function()
        _G.Time = saved_time
        if type(_G.Time) == "table" then
            _G.Time.time = 0
        end
        _tts_mock.restore()
    end)

    local function claim(target, cb)
        Bridge.claim_standee_for_card("Citadel Crossbowman", "player1", target or TARGET, cb)
    end

    -- A game clock that runs on: each parked wait elapses `factor` times what
    -- it asked for (a slow, uneven frame rate), and Time.time follows it.
    local FACTORS = { 1.0, 1.9, 1.2, 2.6, 1.05, 1.5, 3.1, 1.3 }
    local function clocked()
        _G.Time = { time = 0 }
        -- S98 round 2: with the clock running a motion writes every frame.
        _tts_mock.wait_frames_defer(true)
        local i = 0
        local max_dt = 0
        local function advance()
            i = i + 1
            local dt = (_tts_mock.wait_time_seconds(1) or 0) * FACTORS[(i - 1) % #FACTORS + 1]
            max_dt = math.max(max_dt, dt)
            w.clock = w.clock + dt
            _G.Time.time = w.clock
            _tts_mock.wait_time_step()
        end
        local function run_out()
            for _ = 1, 2000 do
                if _tts_mock.wait_time_pending() == 0 then
                    return
                end
                advance()
            end
            error("the animation never finished")
        end
        return advance, run_out, function()
            return max_dt
        end
    end

    -- ---------- fix 1: a player picking the standee up ends the walk ----------

    it("P1. Bridge.stop_standee_motion ends a glide now: queue dropped, unlocked, no more writes", function()
        local o = w.add("g", { 0, 1.1, 0 })
        unit_at("u", "g", { 4, 1, 0 })
        Bridge.move_standee_along("g", { x = 4, y = 1, z = 0 }, { { 0, 1, 0 }, { 4, 1, 0 } })
        for _ = 1, 6 do
            w.advance()
        end
        State.units.u.position = { 4, 1, 4 }
        Bridge.move_standee_along("g", { x = 4, y = 1, z = 4 }, nil) -- queued
        local n = #w.ops("pos", "g")
        assert.is_true(Bridge.stop_standee_motion("g"))
        assert.is_false(o.locked, "unlocked for the hand")
        assert.is_false(Bridge.standee_in_motion("g"))
        w.run_out()
        assert.are.equal(n, #w.ops("pos", "g"), "nothing written after the stop (queued walk dropped too)")
        assert.are.equal(0, #w.ops("smooth"), "no settle move: the hand has it")
        assert.is_false(o.locked)
        assert.are.same({ 4, 1, 4 }, State.units.u.position, "State is untouched")
        assert.is_false(Bridge.stop_standee_motion("g"), "nothing left to stop")
    end)

    it("P1b. ... and a claim flight the same way", function()
        local o = w.add("cc01", TRAY)
        claim()
        w.advance()
        assert.is_true(Bridge.stop_standee_motion("cc01"))
        assert.is_false(o.locked)
        local n = #w.ops("pos", "cc01")
        w.run_out()
        assert.are.equal(n, #w.ops("pos", "cc01"), "no write after the stop")
        assert.are.equal(0, #w.ops("smooth"))
        assert.is_false(o.locked)
        assert.is_false(Bridge.standee_in_motion("cc01"))
        assert.is_false(Bridge.stop_standee_motion(nil))
    end)

    it("P2. backstop: a glide whose standee is moved by someone else stops writing, unlocked", function()
        local o = w.add("g", { 0, 1.1, 0 })
        unit_at("u", "g", { 4, 1, 0 })
        Bridge.move_standee_along("g", { x = 4, y = 1, z = 0 }, { { 0, 1, 0 }, { 4, 1, 0 } })
        for _ = 1, 6 do
            w.advance()
        end
        State.units.u.position = { 4, 1, 4 }
        Bridge.move_standee_along("g", { x = 4, y = 1, z = 4 }, nil) -- queued
        o.setPosition({ 9, 2.5, 9 }) -- a hand (no pickup event reached us)
        local n = #w.ops("pos", "g")
        w.run_out()
        assert.are.equal(n, #w.ops("pos", "g"), "the glide wrote nothing more, the queue never played")
        assert.are.equal(0, #w.ops("smooth"))
        assert.are.same({ x = 9, y = 2.5, z = 9 }, o.here)
        assert.is_false(o.locked)
        assert.is_false(Bridge.standee_in_motion("g"))
    end)

    it("P2b. a glide whose position write did not take is not mistaken for a hand", function()
        local o = w.add("g", { 0, 1.1, 0 })
        unit_at("u", "g", { 4, 1, 0 })
        Bridge.move_standee_along("g", { x = 4, y = 1, z = 0 }, { { 0, 1, 0 }, { 4, 1, 0 } })
        w.advance()
        w.advance()
        w.advance()
        local real = o.setPosition
        local fails = 1
        o.setPosition = function(p)
            if fails > 0 then
                fails = fails - 1
                error("one bad frame")
            end
            real(p)
        end
        w.run_out()
        assert.are.same({ x = 4, y = 1.1, z = 0 }, o.here, "it still landed")
        assert.is_true(#w.ops("pos", "g") > 30, "and glided on after the bad frame")
        assert.is_false(o.locked)
    end)

    it("P2c. the backstop holds for a QUEUED walk too", function()
        local o = w.add("g", { 0, 1.1, 0 })
        unit_at("u", "g", { 4, 1, 0 })
        Bridge.move_standee_along("g", { x = 4, y = 1, z = 0 }, { { 0, 1, 0 }, { 4, 1, 0 } })
        w.advance()
        State.units.u.position = { 4, 1, 4 }
        Bridge.move_standee_along("g", { x = 4, y = 1, z = 4 }, nil) -- queued
        for _ = 1, 200 do
            w.advance()
            if o.here.z > 1 then
                break -- well into the queued chord
            end
        end
        assert.is_true(Bridge.standee_in_motion("g"))
        o.setPosition({ -3, 2.5, -3 })
        local n = #w.ops("pos", "g")
        w.run_out()
        assert.are.equal(n, #w.ops("pos", "g"))
        assert.is_false(o.locked)
        assert.is_false(Bridge.standee_in_motion("g"))
    end)

    -- ---------- fix 2: progress by the game clock ----------

    it("T1. with Time.time running on at an uneven, slow frame rate the glide still takes exactly 1.5 s", function()
        local advance, run_out, max_dt = clocked()
        w.add("g", { 0, 1.1, 0 })
        unit_at("u", "g", { 6, 1, 0 })
        Bridge.move_standee_along("g", { x = 6, y = 1, z = 0 }, { { 0, 1, 0 }, { 6, 1, 0 } })
        advance() -- the start pause
        local t_start = w.clock
        run_out()
        local pos = w.ops("pos", "g")
        local land = first_at(pos, 6, 0)
        assert.is_truthy(land)
        assert.is_true(land.t >= t_start + 1.5 - EPS, "not before 1.5 s of motion (" .. (land.t - t_start) .. ")")
        assert.is_true(
            land.t <= t_start + 1.5 + max_dt() + EPS,
            "within one frame of 1.5 s (" .. (land.t - t_start) .. ")"
        )
        for _, p in ipairs(pos) do
            if p.t > t_start and p.t < land.t then
                assert.is_near(6 * (p.t - t_start) / 1.5, p.x, 1e-6, "on the clock at t " .. p.t)
                assert.is_true(p.x < 6, "never overshoots")
            end
        end
        assert.are.equal(6, pos[#pos].x)
    end)

    it("T1b. a queued walk is clocked from where the last one ended", function()
        local advance, run_out, max_dt = clocked()
        w.add("g", { 0, 1.1, 0 })
        unit_at("u", "g", { 4, 1, 0 })
        Bridge.move_standee_along("g", { x = 4, y = 1, z = 0 }, { { 0, 1, 0 }, { 4, 1, 0 } })
        advance()
        local t_start = w.clock
        State.units.u.position = { 4, 1, 4 }
        Bridge.move_standee_along("g", { x = 4, y = 1, z = 4 }, { { 4, 1, 0 }, { 4, 1, 4 } })
        run_out()
        local pos = w.ops("pos", "g")
        local a, b = first_at(pos, 4, 0), first_at(pos, 4, 4)
        assert.is_true(a.t >= t_start + 1.5 - EPS and a.t <= t_start + 1.5 + max_dt() + EPS)
        assert.is_true(b.t >= a.t + 1.5 - EPS and b.t <= a.t + 1.5 + max_dt() + EPS, b.t - a.t)
    end)

    it("T2. the claim flight takes exactly its second on the game clock", function()
        local _, run_out, max_dt = clocked()
        w.add("cc01", TRAY)
        claim()
        run_out()
        local pos = w.ops("pos", "cc01")
        local land = first_at(pos, TARGET[1], TARGET[3])
        local dur = Bridge.STANDEE_CLAIM_FLIGHT_S
        assert.is_truthy(land)
        -- the landing is the first write ON the target in x, z and y
        local landed = nil
        for _, p in ipairs(pos) do
            if not landed and math.abs(p.x - TARGET[1]) < EPS and math.abs(p.z - TARGET[3]) < EPS then
                if math.abs(p.y - TARGET[2]) < EPS then
                    landed = p
                end
            end
        end
        assert.is_truthy(landed)
        assert.is_true(landed.t >= dur - EPS, "not early: " .. landed.t)
        assert.is_true(landed.t <= dur + max_dt() + EPS, "within one frame: " .. landed.t)
    end)

    it("T3. no Time global: the tick count still times the glide", function()
        _G.Time = nil
        w.add("g", { 0, 1.1, 0 })
        unit_at("u", "g", { 2, 1, 0 })
        Bridge.move_standee_along("g", { x = 2, y = 1, z = 0 }, { { 0, 1, 0 }, { 2, 1, 0 } })
        w.run_out()
        local land = first_at(w.ops("pos"), 2, 0)
        assert.is_true(math.abs(land.t - 1.85) <= Bridge.PATH_GLIDE_TICK_S + EPS)
    end)

    it("T4. the tick cap still ends a glide on final when the clock never reaches the duration", function()
        _G.Time = { time = 0 }
        w.add("g", { 0, 1.1, 0 })
        unit_at("u", "g", { 2, 1, 0 })
        local saved = Bridge.PATH_GLIDE_MAX_TICKS
        Bridge.PATH_GLIDE_MAX_TICKS = 5
        Bridge.move_standee_along("g", { x = 2, y = 1, z = 0 }, { { 0, 1, 0 }, { 2, 1, 0 } })
        local ok = pcall(w.run_out)
        Bridge.PATH_GLIDE_MAX_TICKS = saved
        assert.is_true(ok)
        local pos = w.ops("pos")
        assert.are.equal(2, pos[#pos].x)
    end)

    -- ---------- fix 3: lift in place, travel at height, lower vertically ----------

    it("F3. the claim flight lifts straight up, carries at height, sets straight down", function()
        w.add("cc01", TRAY)
        claim()
        w.run_out()
        local pos = w.ops("pos", "cc01")
        local peak = 0
        for _, p in ipairs(pos) do
            peak = math.max(peak, p.y)
        end
        local lifts, carries, lowers = 0, 0, 0
        for i, p in ipairs(pos) do
            local at_from = math.abs(p.x - TRAY[1]) < EPS and math.abs(p.z - TRAY[3]) < EPS
            local at_to = math.abs(p.x - TARGET[1]) < EPS and math.abs(p.z - TARGET[3]) < EPS
            local high = math.abs(p.y - peak) < EPS
            assert.is_true(at_from or at_to or high, "write " .. i .. " moves sideways below the peak")
            if at_from and not high then
                lifts = lifts + 1
            elseif at_to and not high and i < #pos then
                lowers = lowers + 1
            elseif high and not at_from and not at_to then
                carries = carries + 1
            end
        end
        assert.is_true(lifts >= 3 and carries >= 10 and lowers >= 3, lifts .. "/" .. carries .. "/" .. lowers)
        assert.is_true(peak >= TRAY[2] + Bridge.STANDEE_CLAIM_FLIGHT_LIFT - EPS)
    end)

    -- ---------- fix 4: a claim flight drops a busy walker first ----------

    it("F4. a claim of a standee whose walk is still busy drops the walker; the flight is not unlocked", function()
        local o = w.add("cc01", { 0, 1.1, 0 })
        unit_at("u", "cc01", { 4, 1, 0 })
        Bridge.move_standee_along("cc01", { x = 4, y = 1, z = 0 }, { { 0, 1, 0 }, { 4, 1, 0 } })
        w.advance()
        w.advance()
        State.units.u = nil -- defeated mid-glide; its standee is free to be claimed
        claim()
        assert.is_nil(Bridge._standee_walks.cc01, "the walker is dropped at once")
        w.advance()
        assert.is_true(o.locked, "the stale walk tick did not unlock the flying standee")
        w.run_out()
        assert.are.same({ x = TARGET[1], y = TARGET[2], z = TARGET[3] }, o.here)
        assert.is_false(o.locked)
    end)

    -- ---------- fix 5: the bot's two doors ----------

    it("B1. Bridge.any_standee_in_motion is true exactly while a walk or a flight runs", function()
        assert.is_false(Bridge.any_standee_in_motion())
        w.add("g", { 0, 1.1, 0 })
        unit_at("u", "g", { 2, 1, 0 })
        Bridge.move_standee_along("g", { x = 2, y = 1, z = 0 }, { { 0, 1, 0 }, { 2, 1, 0 } })
        assert.is_true(Bridge.any_standee_in_motion())
        w.run_out()
        assert.is_false(Bridge.any_standee_in_motion())
        w.add("cc01", TRAY)
        claim()
        assert.is_true(Bridge.any_standee_in_motion())
        w.run_out()
        assert.is_false(Bridge.any_standee_in_motion())
    end)

    local function assert_continuous(pos, bound)
        for i = 2, #pos do
            local a, b = pos[i - 1], pos[i]
            local d = math.sqrt((b.x - a.x) ^ 2 + (b.z - a.z) ^ 2)
            assert.is_true(d < bound, "write " .. i .. " jumped " .. d)
        end
    end

    it("B2. Bridge.retarget_claimed_standee inside the callback redirects the flight, no snap", function()
        local o = w.add("cc01", TRAY)
        local NEW = { 2, 1.1, -9 }
        local res = nil
        claim(TARGET, function(_, guid)
            res = Bridge.retarget_claimed_standee(guid, { x = NEW[1], y = NEW[2], z = NEW[3] })
        end)
        assert.is_true(res)
        w.run_out()
        local pos = w.ops("pos", "cc01")
        assert.is_nil(first_at(pos, TARGET[1], TARGET[3]), "never went to the old target")
        assert_continuous(pos, 3)
        assert.are.same({ x = NEW[1], y = NEW[2], z = NEW[3] }, o.here)
        assert.is_false(o.locked)
        assert.is_false(Bridge.standee_in_motion("cc01"))
    end)

    it("B2b. ... and mid-flight, from where it is, without lifting it again", function()
        local o = w.add("cc01", TRAY)
        claim()
        for _ = 1, 14 do
            w.advance()
        end
        local before = #w.ops("pos", "cc01")
        local peak = 0
        for _, p in ipairs(w.ops("pos", "cc01")) do
            peak = math.max(peak, p.y)
        end
        assert.is_true(Bridge.retarget_claimed_standee("cc01", { x = 10, y = 1.1, z = 10 }))
        w.run_out()
        local pos = w.ops("pos", "cc01")
        assert.is_true(#pos > before + 10, "it flew on")
        assert_continuous(pos, 3)
        for i = before + 1, #pos do
            assert.is_true(pos[i].y <= peak + EPS, "not lifted a second time")
        end
        assert.are.same({ x = 10, y = 1.1, z = 10 }, o.here)
        assert.is_false(o.locked)
    end)

    it("B2c. no flight in the air: false, nothing written", function()
        local o = w.add("cc01", TRAY)
        assert.is_false(Bridge.retarget_claimed_standee("cc01", { x = 1, y = 1.1, z = 1 }))
        assert.is_false(Bridge.retarget_claimed_standee(nil, { x = 1, y = 1.1, z = 1 }))
        claim()
        w.run_out()
        local n = #w.log
        assert.is_false(Bridge.retarget_claimed_standee("cc01", { x = 1, y = 1.1, z = 1 }), "landed already")
        assert.are.equal(n, #w.log)
        assert.is_false(o.locked)
    end)

    -- ---------- fix 6: review_bridge m1 / m2 / m3 spec gaps ----------

    it("M1. a throw inside a flight tick (a write faulting) still lands it on the target, unlocked", function()
        local o = w.add("cc01", TRAY)
        claim()
        w.advance()
        local real = o.setPosition
        local fails = 1
        o.setPosition = function(p)
            if fails > 0 then
                fails = fails - 1
                error("CLR NRE")
            end
            real(p)
        end
        assert.has_no.errors(function()
            w.run_out()
        end)
        assert.are.same({ x = TARGET[1], y = TARGET[2], z = TARGET[3] }, o.here)
        assert.is_false(o.locked)
        assert.is_false(Bridge.standee_in_motion("cc01"))
    end)

    it("M2. a stale flight tick after a re-claim leaves the new flight's lock alone", function()
        local o = w.add("cc01", TRAY)
        claim()
        for _ = 1, 5 do
            w.advance()
        end
        claim({ 9, 1.1, 9 })
        w.advance() -- the old flight's tick and the new flight's first tick
        assert.is_true(o.locked, "still locked on the tick right after the take-over")
        w.run_out()
        assert.is_false(o.locked)
    end)

    it("M2b. ... and after a move takes the standee over", function()
        local o = w.add("cc01", TRAY)
        claim()
        State.add_test_unit({ unit_id = "u", guid = "cc01", position = { TARGET[1], TARGET[2], TARGET[3] } })
        for _ = 1, 5 do
            w.advance()
        end
        Bridge.move_unit("u", { 8, 1.1, -6 })
        w.advance()
        assert.is_true(o.locked, "the glide still holds it")
        w.run_out()
        assert.is_false(o.locked)
    end)

    it("M3. an outside smooth move with no cancel (Undo's blanket loop) stops the flight", function()
        local o = w.add("cc01", TRAY)
        claim()
        for _ = 1, 4 do
            w.advance()
        end
        local moving = false
        o.isSmoothMoving = function()
            return moving
        end
        o.setPositionSmooth = function()
            moving = true -- started, not yet moved a frame
        end
        o.setPositionSmooth({ 0, 1.1, 0 })
        local n = #w.ops("pos", "cc01")
        w.run_out()
        assert.are.equal(n, #w.ops("pos", "cc01"), "the flight did not fight the smooth move")
        assert.is_false(o.locked)
        assert.is_false(Bridge.standee_in_motion("cc01"))
    end)
end)

-- ============================================================
-- S98 round 2 (owner, on the fluid preview: "I can see individual movement
-- frames ... the continuous movement does not read as continuous"). Measured
-- live: TTS drew a frame every 15.6 ms while Wait.time(0.03) fired every
-- 31-38 ms, so a moving standee changed position on every 2nd or 3rd frame.
-- Once the game clock runs, a glide and a claim flight write EVERY frame.
-- ============================================================

describe("S98 round 2: a motion writes every rendered frame", function()
    local w
    local TRAY = { -20, 1.1, 5 }
    local TARGET = { 4, 1.1, -6 }
    local saved_time, saved_flag
    before_each(function()
        _tts_mock.snapshot()
        saved_time = _G.Time
        saved_flag = Bridge.MOTION_PER_FRAME
        State.init()
        Events.reset()
        Bridge._path_walk_gen = {}
        Bridge._standee_walks = {}
        Bridge._standee_flights = {}
        Bridge._claimed_standee_return = {}
        Bridge._pool_pending_slots = {}
        _tts_mock.wait_time_defer(true)
        _tts_mock.wait_frames_defer(true)
        _G.Time = { time = 0 }
        w = world()
    end)
    after_each(function()
        _G.Time = saved_time
        if type(_G.Time) == "table" then
            _G.Time.time = 0
        end
        Bridge.MOTION_PER_FRAME = saved_flag
        _tts_mock.restore()
    end)

    -- Each parked registration elapses `dt` of game clock (a fixed frame rate),
    -- whatever it asked for; returns the delays the motion asked for.
    local function run_at(dt)
        local asked = {}
        for _ = 1, 5000 do
            if _tts_mock.wait_time_pending() == 0 then
                return asked
            end
            table.insert(asked, _tts_mock.wait_time_seconds(1))
            w.clock = w.clock + dt
            _G.Time.time = w.clock
            _tts_mock.wait_time_step()
        end
        error("the animation never finished")
    end

    local function count(list, v)
        local n = 0
        for _, x in ipairs(list) do
            if math.abs(x - v) < 1e-9 then
                n = n + 1
            end
        end
        return n
    end

    local function glide()
        w.add("g", { 0, 1.1, 0 })
        unit_at("u", "g", { 6, 1, 0 })
        Bridge.move_standee_along("g", { x = 6, y = 1, z = 0 }, { { 0, 1, 0 }, { 6, 1, 0 } })
    end

    it("F1. a glide's writes go out a frame apart, not on the 30 ms tick", function()
        glide()
        local asked = run_at(1 / 64)
        -- the start pause, then ONE tick before the clock is seen running
        assert.are.equal(Bridge.PATH_GLIDE_START_PAUSE_S, asked[1])
        assert.are.equal(1, count(asked, Bridge.PATH_GLIDE_TICK_S), "one tick only")
        assert.is_true(count(asked, 1 / 60) >= 90, "a frame per write: " .. count(asked, 1 / 60))
        local pos = w.ops("pos", "g")
        assert.are.equal(6, pos[#pos].x)
    end)

    it("F2. at 240 fps the glide still takes its 1.5 s (the tick backstop allows for frames)", function()
        glide()
        local asked = run_at(1 / 240)
        local t_start = Bridge.PATH_GLIDE_START_PAUSE_S <= 1 / 240 and 0 or 1 / 240
        local land = first_at(w.ops("pos", "g"), 6, 0)
        assert.is_truthy(land)
        assert.is_true(land.t >= t_start + 1.5 - 1 / 240 - EPS, "not cut short: " .. land.t)
        assert.is_true(#asked > 300)
    end)

    it("F3. MOTION_PER_FRAME = false keeps the 30 ms tick", function()
        Bridge.MOTION_PER_FRAME = false
        glide()
        local asked = run_at(1 / 64)
        assert.are.equal(0, count(asked, 1 / 60))
    end)

    it("F5. a coarse Time.time (hours into a session) still gives even steps: delta_time smooths it", function()
        -- measured live at 42437 s: Time.time moved 15.6 / 19.5 ms a frame
        -- while Time.delta_time read 16.7 ms
        local Q = 1 / 256
        local real = 42437
        Bridge._smooth_clock = {}
        _G.Time = { time = math.floor(real / Q) * Q, delta_time = 1 / 60 }
        glide()
        for _ = 1, 5000 do
            if _tts_mock.wait_time_pending() == 0 then
                break
            end
            real = real + 1 / 60
            w.clock = real
            _G.Time.time = math.floor(real / Q) * Q
            _tts_mock.wait_time_step()
        end
        local pos = w.ops("pos", "g")
        local lo, hi = math.huge, 0
        for i = 3, #pos - 1 do
            local d = pos[i].x - pos[i - 1].x
            lo, hi = math.min(lo, d), math.max(hi, d)
        end
        -- 6" over 1.5 s at 60 fps: 1/15" a frame, every frame
        assert.is_near(6 / 90, lo, 1e-6, "even: smallest step")
        assert.is_near(6 / 90, hi, 1e-6, "even: largest step")
        assert.are.equal(6, pos[#pos].x)
    end)

    it("F6. the smoothed clock resyncs to Time.time's pace after a gap of frames", function()
        -- S98 round 3: a gap past the hitch limit (here a second unseen) is a
        -- STALL, not a resync -- the motion clock moves one frame and runs on
        -- behind Time.time from there (amended from "takes Time.time": the
        -- owner chose hold-then-continue over catch-up, 2026-11-10).
        Bridge._smooth_clock = {}
        _G.Time = { time = 10, delta_time = 1 / 60 }
        assert.are.equal(10, Bridge._clock_now())
        _G.Time.time = 10 + 1 / 64 -- one coarse frame later
        assert.is_near(10 + 1 / 60, Bridge._clock_now(), 1e-9)
        assert.is_near(10 + 1 / 60, Bridge._clock_now(), 1e-9, "same frame, same reading")
        _G.Time.time = 11 -- a second unseen: a stall, one frame of motion
        assert.is_near(10 + 2 / 60, Bridge._clock_now(), 1e-9)
        _G.Time.time = 11 + 2 / 60 -- two frames unseen: inside the hitch limit, Time.time's pace
        assert.is_near(10 + 4 / 60, Bridge._clock_now(), 1e-9, "a gap of frames keeps Time.time's pace")
        _G.Time.delta_time = nil
        _G.Time.time = 11.5
        assert.are.equal(11.5, Bridge._clock_now(), "no delta_time: Time.time")
    end)

    -- S98 round 3 (owner, on the per-frame preview: "it also freeze-jumps a lot
    -- of times"). Measured live with a game loaded and nothing touching it:
    -- TTS stalls ~60 ms every ~6 s and ~150 ms every ~10 s (its own memory
    -- cleanup -- a Lua allocator made the 60 ms ones come every 1.3 s). A
    -- clock-timed motion then JUMPED to where the clock said it should be.
    -- Now a stalled frame counts as one ordinary frame: hold, then continue.
    it("H1. a 150 ms stall mid-glide holds and continues: no step longer than a frame's", function()
        Bridge._smooth_clock = {}
        _G.Time = { time = 100, delta_time = 1 / 60 }
        glide()
        local real, n = 100, 0
        for _ = 1, 5000 do
            if _tts_mock.wait_time_pending() == 0 then
                break
            end
            n = n + 1
            local dt = (n == 40) and 0.15 or 1 / 60
            real = real + dt
            w.clock = real
            _G.Time.time = real
            _G.Time.delta_time = dt
            _tts_mock.wait_time_step()
        end
        local pos = w.ops("pos", "g")
        local hi = 0
        for i = 3, #pos do
            hi = math.max(hi, pos[i].x - pos[i - 1].x)
        end
        assert.is_true(hi <= 6 / 90 + 1e-6, "largest step " .. hi .. " (a jump would be ~0.6)")
        assert.are.equal(6, pos[#pos].x)
        local land = first_at(pos, 6, 0)
        assert.is_true(land.t > 100 + 1.5 + 0.1, "the stall lengthens the move: " .. (land.t - 100))
    end)

    it("H2. the clock moves one frame across a stall, then runs at Time.time's pace behind it", function()
        Bridge._smooth_clock = {}
        _G.Time = { time = 50, delta_time = 1 / 60 }
        Bridge._clock_now()
        for _ = 1, 10 do
            _G.Time.time = _G.Time.time + 1 / 60
            Bridge._clock_now()
        end
        local before = Bridge._clock_now()
        _G.Time.time = _G.Time.time + 0.06 -- the ~60 ms kind
        _G.Time.delta_time = 0.06
        assert.is_near(before + 1 / 60, Bridge._clock_now(), 1e-6, "one frame, not 60 ms")
        _G.Time.time = _G.Time.time + 1 / 60
        _G.Time.delta_time = 1 / 60
        assert.is_near(before + 2 / 60, Bridge._clock_now(), 1e-6, "then the normal pace")
    end)

    it("H3. a slow machine (15 fps every frame) is not a stall: the glide still takes 1.5 s", function()
        Bridge._smooth_clock = {}
        _G.Time = { time = 200, delta_time = 1 / 15 }
        glide()
        local real = 200
        for _ = 1, 5000 do
            if _tts_mock.wait_time_pending() == 0 then
                break
            end
            real = real + 1 / 15
            w.clock = real
            _G.Time.time = real
            _tts_mock.wait_time_step()
        end
        local land = first_at(w.ops("pos", "g"), 6, 0)
        assert.is_truthy(land)
        -- measured 1.60 s; a fixed 50 ms limit (every 15 fps frame a stall) takes 2.07 s
        assert.is_true(land.t - 200 <= 1.5 + Bridge.PATH_GLIDE_START_PAUSE_S, "took " .. (land.t - 200))
    end)

    it("H4. Time.time going backwards (a reload) resets the clock to it", function()
        Bridge._smooth_clock = {}
        _G.Time = { time = 300, delta_time = 1 / 60 }
        Bridge._clock_now()
        _G.Time.time = 301 -- a stall: the clock now runs behind
        Bridge._clock_now()
        _G.Time.time = 5
        assert.are.equal(5, Bridge._clock_now())
    end)

    it("F4. a claim flight writes every frame too", function()
        w.add("cc01", TRAY)
        Bridge.claim_standee_for_card("Citadel Crossbowman", "player1", TARGET, function() end)
        local asked = run_at(1 / 64)
        assert.are.equal(1, count(asked, Bridge.PATH_GLIDE_TICK_S), "only the first tick, before the clock runs")
        assert.is_true(count(asked, 1 / 60) >= 55, "a frame per write: " .. count(asked, 1 / 60))
        local pos = w.ops("pos", "cc01")
        assert.are.same({ TARGET[1], TARGET[3] }, { pos[#pos].x, pos[#pos].z })
    end)
end)
