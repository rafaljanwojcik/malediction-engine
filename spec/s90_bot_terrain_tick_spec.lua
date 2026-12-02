-- S90: the bot's terrain search never holds one tick for seconds.
--
-- Measured LIVE (TTS, os.clock in the VM, a full 8-piece board): one
-- Bot.tick took 5824 ms -- the probe (Bot.piece_footprint, ~1306 ms), the
-- lattice build (~150-250 ms) AND the first 150-call validation slice
-- (~7.5 ms a call) all ran in the SAME tick. Fix:
--   * the search is staged: a PROBE tick, a COARSE-lattice tick, a FINE-lattice
--     tick (when the fine pass is on), then validation slices -- no tick does
--     two of these, and no preparation tick validates anything;
--   * a driver slice also stops on a wall-clock budget, Bot.TERRAIN_SLICE_MS,
--     read off Bot._clock (os.clock); TERRAIN_VALIDATION_BUDGET stays the
--     call-count cap; a slice always checks at least one WHOLE candidate;
--   * the synchronous entries (Bot.terrain_search_new / Bot.terrain_points)
--     are unchanged: they still prepare and walk the whole search in one call.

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
local saved

---A minimal TTS terrain piece: positions stick, it never dies.
local function piece(guid, pos, size)
    local o = { type = "Generic", resting = true, locked = true }
    o.pos = { x = pos[1], y = pos[2], z = pos[3] }
    o.rot = { x = 0, y = 0, z = 0 }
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
        return { x = o.rot.x, y = o.rot.y, z = o.rot.z }
    end
    o.setPosition = function(p)
        o.pos = { x = p.x or p[1], y = p.y or p[2], z = p.z or p[3] }
    end
    o.setPositionSmooth = o.setPosition
    o.setRotation = function(r)
        o.rot = { x = r.x or r[1], y = r.y or r[2], z = r.z or r[3] }
    end
    o.setLock = function(b)
        o.locked = b
    end
    o.isDestroyed = function()
        return false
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

---The bot's (Blue's) terrain turn, reached the way the engine reaches it.
local function terrain_turn(big_size)
    State.bot_players = { player2 = true }
    State.current_phase = "setup"
    Placement.reset()
    Placement.set_terrain_count(4)
    State.terrain_trays.player1 = {
        terrain_1 = { guid = "RED", tray_pos = { -8, 1.1, -19 }, size = "piece_1", size_area = 4.8, index = 1 },
    }
    State.terrain_trays.player2 = {
        terrain_1 = { guid = "BIG", tray_pos = { 8, 1.1, 19 }, size = "piece_1", size_area = 4.8, index = 1 },
    }
    piece("RED", { -8, 1.1, -19 }, { 6, 4 })
    piece("BIG", { 8, 1.1, 19 }, big_size or { 6, 4 })
    Placement.start()
    State.placement._activated = true
    State.placement.turn = 2
end

---A 6" piece down in the centre: the second search walks an illegal head.
local function centre_piece(size)
    State.terrain_pieces = {
        {
            guid = "RED",
            footprint = Geometry.obb_footprint({ x = 0, y = 1, z = 0 }, { x = size, y = 1, z = size }, 0),
        },
    }
end

---Spies on the three costs; `counts()` reads (and zeroes) them.
local function spy_costs()
    local c = { probe = 0, score = 0, validate = 0 }
    local real_fp, real_score, real_val = Bot.piece_footprint, Bot.terrain_score, Placement.validate_terrain_placement
    Bot.piece_footprint = function(...)
        c.probe = c.probe + 1
        return real_fp(...)
    end
    Bot.terrain_score = function(...)
        c.score = c.score + 1
        return real_score(...)
    end
    Placement.validate_terrain_placement = function(...)
        c.validate = c.validate + 1
        return real_val(...)
    end
    finally(function()
        Bot.piece_footprint, Bot.terrain_score, Placement.validate_terrain_placement = real_fp, real_score, real_val
    end)
    return function()
        local out = { probe = c.probe, score = c.score, validate = c.validate }
        c.probe, c.score, c.validate = 0, 0, 0
        return out
    end
end

---A fake clock (seconds) that the validator advances by `per_call_ms`.
local function fake_clock(per_call_ms)
    local t = { now = 0 }
    local real_val = Placement.validate_terrain_placement
    Placement.validate_terrain_placement = function(...)
        t.now = t.now + per_call_ms / 1000
        return real_val(...)
    end
    Bot._clock = function()
        return t.now
    end
    finally(function()
        Placement.validate_terrain_placement = real_val
    end)
    return t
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
    objs = {}
    saved = {
        clock = Bot._clock,
        slice_ms = Bot.TERRAIN_SLICE_MS,
        budget = Bot.TERRAIN_VALIDATION_BUDGET,
        fine = Bot.TERRAIN_FINE_STEP,
    }
    _G.getObjectFromGUID = function(g) -- luacheck: ignore 122
        return objs[g]
    end
    _G.printToAll = function() end -- luacheck: ignore 122
end)

after_each(function()
    Bot._clock = saved.clock
    Bot.TERRAIN_SLICE_MS = saved.slice_ms
    Bot.TERRAIN_VALIDATION_BUDGET = saved.budget
    Bot.TERRAIN_FINE_STEP = saved.fine
    Bot._terrain_search = nil
    State.bot_players = {}
    State.pending_decision = nil
    _tts_mock.restore()
end)

-- =========================================================================
describe("S90 -- the terrain search's tick staging", function()
    it("the defaults: a 120 ms slice clock read off os.clock", function()
        assert.are.equal(120, Bot.TERRAIN_SLICE_MS)
        assert.are.equal(os.clock, Bot._clock)
    end)

    it("probe tick, coarse tick, fine tick, then slices: no tick does two, none prepares and validates", function()
        terrain_turn()
        centre_piece(6)
        local counts = spy_costs()
        local ticks = {}
        for _ = 1, 40 do
            local w = Bot.tick()
            local c = counts()
            c.word = w
            table.insert(ticks, c)
            if w ~= "searching" then
                break
            end
        end
        -- Tick 1: the probe only.
        assert.are.same({ probe = 1, score = 0, validate = 0, word = "searching" }, ticks[1])
        -- Tick 2: the coarse lattice only (2" step on a 30" board: 15 x 15).
        assert.are.equal(0, ticks[2].probe)
        assert.are.equal(0, ticks[2].validate)
        assert.is_true(ticks[2].score > 0, "the coarse lattice is built on tick 2")
        assert.are.equal("searching", ticks[2].word)
        -- Tick 3: the fine lattice only.
        assert.are.equal(0, ticks[3].probe)
        assert.are.equal(0, ticks[3].validate)
        assert.is_true(ticks[3].score > 0, "the fine lattice is built on tick 3")
        assert.are.equal("searching", ticks[3].word)
        -- Every later tick validates and builds nothing.
        assert.is_true(#ticks >= 4)
        for i = 4, #ticks do
            assert.are.equal(0, ticks[i].probe, "tick " .. i)
            assert.are.equal(0, ticks[i].score, "tick " .. i)
        end
        assert.is_true(ticks[4].validate > 0, "the first slice runs on tick 4")
        local probes = 0
        for _, t in ipairs(ticks) do
            probes = probes + t.probe
        end
        assert.are.equal(1, probes, "the piece is probed once per search")
    end)

    it("with the fine pass off, the slices start right after the coarse tick", function()
        terrain_turn()
        centre_piece(6)
        Bot.TERRAIN_FINE_STEP = nil
        local counts = spy_costs()
        local ticks = {}
        for _ = 1, 3 do
            Bot.tick()
            table.insert(ticks, counts())
        end
        assert.are.same({ 1, 0, 0 }, { ticks[1].probe, ticks[1].score, ticks[1].validate })
        assert.are.same({ 0, 0 }, { ticks[2].probe, ticks[2].validate })
        assert.is_true(ticks[2].score > 0)
        assert.are.same({ 0, 0 }, { ticks[3].probe, ticks[3].score })
        assert.is_true(ticks[3].validate > 0)
    end)

    it("a piece with no footprint: the probe tick still answers searching, the next tick skips", function()
        terrain_turn()
        local real = Bot.piece_footprint
        Bot.piece_footprint = function()
            return nil
        end
        finally(function()
            Bot.piece_footprint = real
        end)
        assert.are.equal("searching", Bot.tick())
        assert.is_true(Bot._terrain_search.done)
        assert.are.equal("acted", Bot.tick())
        assert.is_true(State.placement.skip_request.p2)
    end)

    it("the synchronous entries still prepare everything in one call", function()
        terrain_turn()
        local st = Bot.terrain_search_new("BIG", 3)
        assert.is_true(#st.cands > 0)
        assert.is_not_nil(st.fp)
        -- A search stepped before it was prepared prepares itself first.
        local st2 = Bot.terrain_search_begin("BIG", 3)
        assert.are.equal(0, #st2.cands)
        Bot.terrain_search_step(st2, math.huge)
        assert.are.same(Bot.terrain_points("BIG", 3), st2.out)
    end)
end)

-- =========================================================================
describe("S90 -- the slice's wall-clock budget", function()
    it("a slice stops once TERRAIN_SLICE_MS has run out, between whole candidates", function()
        terrain_turn()
        -- Empty board: the head candidates are legal, 5 checks each; 10 ms a
        -- check, so 50 ms a candidate: 50, 100 (< 120 -- go on), 150 -> stop.
        fake_clock(10)
        local st = Bot.terrain_search_new("BIG", 100)
        Bot.terrain_search_step(st, 150, 120)
        assert.are.equal(15, st.calls)
        assert.are.equal(3, #st.out)
        assert.are.equal(0, st.calls % 5, "no candidate split")
        -- Exactly AT the budget stops too: 24 ms a check -> 120 ms after one.
        local st2 = Bot.terrain_search_new("BIG", 100)
        fake_clock(24)
        Bot.terrain_search_step(st2, 150, 120)
        assert.are.equal(5, st2.calls)
    end)

    it("just under the budget does not stop", function()
        terrain_turn()
        fake_clock(23.8) -- 119 ms after one candidate, 238 after two
        local st = Bot.terrain_search_new("BIG", 100)
        Bot.terrain_search_step(st, 150, 120)
        assert.are.equal(10, st.calls)
    end)

    it("the count cap still governs when the clock has time to spare", function()
        terrain_turn()
        fake_clock(0)
        local st = Bot.terrain_search_new("BIG", 100)
        Bot.terrain_search_step(st, 20, 120)
        assert.are.equal(20, st.calls)
    end)

    it("a slice always checks at least one whole candidate, however late the clock reads", function()
        terrain_turn()
        fake_clock(1000) -- every check is a second
        local st = Bot.terrain_search_new("BIG", 100)
        Bot.terrain_search_step(st, 150, 120)
        assert.are.equal(5, st.calls, "one whole candidate, its five checks")
        assert.are.equal(1, #st.out)
        Bot.terrain_search_step(st, 150, 0)
        assert.are.equal(10, st.calls, "a zero budget still moves on by one candidate")
    end)

    it("the clock is the driver's: a synchronous step with no ms ignores it", function()
        terrain_turn()
        fake_clock(1000)
        local st = Bot.terrain_search_new("BIG", 4)
        assert.is_true(Bot.terrain_search_step(st, math.huge))
        assert.are.equal(4, #st.out)
    end)

    it("no clock (Bot._clock nil): the count cap alone, nothing errors", function()
        terrain_turn()
        Bot._clock = nil
        local st = Bot.terrain_search_new("BIG", 100)
        Bot.terrain_search_step(st, 20, 120)
        assert.are.equal(20, st.calls)
    end)

    it("through the driver: every slice tick stops on TERRAIN_SLICE_MS", function()
        terrain_turn()
        centre_piece(6)
        Bot.TERRAIN_SLICE_MS = 30
        local t = fake_clock(1) -- 1 ms a check: ~30 checks a slice, far under 150
        local per_tick = {}
        local last = 0
        local calls = 0
        local real = Placement.validate_terrain_placement
        Placement.validate_terrain_placement = function(...)
            calls = calls + 1
            return real(...)
        end
        for _ = 1, 400 do
            local before = t.now
            local w = Bot.tick()
            if calls > last then
                table.insert(per_tick, { ms = (t.now - before) * 1000, n = calls - last })
            end
            last = calls
            if w ~= "searching" then
                break
            end
        end
        Placement.validate_terrain_placement = real
        assert.is_true(#per_tick >= 3, "several slices: " .. #per_tick)
        for i, s in ipairs(per_tick) do
            -- At most the budget plus the one candidate that crossed it.
            assert.is_true(s.ms < 30 + 5, "slice " .. i .. " ran " .. s.ms .. " ms")
            assert.is_true(s.n < 150)
        end
        assert.is_true(Bot._terrain_search.done)
        assert.is_true(#Bot._terrain_search.out > 0, "the search still found its points")
    end)
end)

-- =========================================================================
describe("S90 -- the staged, clock-sliced search finds the same points", function()
    local function driver_points(per_call_ms)
        fake_clock(per_call_ms)
        for _ = 1, 2000 do
            Bot.tick()
            local st = Bot._terrain_search
            if st and st.done then
                return st
            end
        end
        return Bot._terrain_search
    end

    it("same points, same order, as the synchronous search (one candidate a slice)", function()
        terrain_turn()
        centre_piece(6)
        local sync = Bot.terrain_search_new("BIG", Bot.TERRAIN_KEEP)
        Bot.terrain_search_step(sync, math.huge)
        assert.is_true(#sync.out > 0)
        local st = driver_points(1000)
        assert.is_true(st.done)
        assert.are.same(sync.out, st.out)
        assert.are.equal(#sync.cands, #st.cands)
        for i, c in ipairs(sync.cands) do
            assert.are.same({ c.x, c.z, c.yaw }, { st.cands[i].x, st.cands[i].z, st.cands[i].yaw }, "cand " .. i)
        end
        assert.are.equal(sync.calls, st.calls, "every candidate checked once, none twice")
        assert.is_true(st.slices > 1)
    end)

    it("same on the exhaustive (nothing legal) search", function()
        terrain_turn({ 7.6, 7.6 })
        centre_piece(7.6)
        local sync = Bot.terrain_search_new("BIG", Bot.TERRAIN_KEEP)
        Bot.terrain_search_step(sync, math.huge)
        local st = driver_points(5)
        assert.is_true(st.done)
        assert.are.same({}, st.out)
        assert.are.same(sync.out, st.out)
        assert.are.equal(sync.calls, st.calls)
        assert.is_true(st.cursor > #st.cands)
    end)
end)
