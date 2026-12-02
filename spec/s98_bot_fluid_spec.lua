-- S98 (owner, after watching a human-vs-bot video: "not fluid ... nothing
-- happens, nothing happens, then pop, fully executed in a split second"):
--
--   F1  Bot.carry (terrain / husk placement) is a visible tick-driven flight:
--       lift in place, travel at the lifted height with the yaw turning,
--       lower onto the target -- setPosition / setRotation every FLY_TICK_S
--       on a LOCKED piece, unlocked before the drop. No setPositionSmooth
--       fast-snap and no 3" one-frame drop. Every old outcome holds.
--   F2  The bot's bid card is carried the same way, FACE-DOWN on every
--       write, to open ground on the bidder's own half (off every terrain
--       footprint), rests there for Bot.BID_SHOW_S, THEN is confirmed --
--       exactly once, with the driver waiting ("bidding") meanwhile.
--   F3  Bidding.REVEAL_PAUSE_SECONDS is 3.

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
local saved_globals
local saved = {}

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

---A stateful stand-in for a TTS terrain piece: positions stick, every write
---is recorded with the lock state it was made under, it can drift and die.
local function piece(guid, pos, size, opts)
    opts = opts or {}
    local o = { type = "Generic", resting = true, destroyed = false, calls = {}, locked = true }
    o.pos = { x = pos[1], y = pos[2], z = pos[3] }
    o.rot = { x = 0, y = opts.yaw or 0, z = 0 }
    o.writes = {}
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
        local q = v(p)
        if o.drift then
            q = o.drift(q)
        end
        o.pos = q
        table.insert(o.writes, { x = q.x, y = q.y, z = q.z, locked = o.locked, yaw = o.rot.y })
    end
    o.setPositionSmooth = function(p)
        table.insert(o.calls, "smooth")
        o.pos = v(p)
    end
    o.setRotation = function(r)
        table.insert(o.calls, "setRotation")
        o.rot = v(r)
    end
    o.setLock = function(b)
        o.locked = b
    end
    o.isDestroyed = function()
        return o.destroyed
    end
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

local BIG_TRAY = { 8, 1.1, 19 }
local SMALL_TRAY = { 2, 1.1, 19 }

local function terrain_turn()
    State.bot_players = { player2 = true }
    State.current_phase = "setup"
    Placement.reset()
    Placement.set_terrain_count(4)
    State.terrain_trays.player1 = {
        terrain_1 = { guid = "RED", tray_pos = { -8, 1.1, -19 }, size = "piece_1", size_area = 4.8, index = 1 },
    }
    State.terrain_trays.player2 = {
        terrain_1 = { guid = "BIG", tray_pos = BIG_TRAY, size = "piece_1", size_area = 4.8, index = 1 },
        terrain_2 = { guid = "SMALL", tray_pos = SMALL_TRAY, size = "piece_2", size_area = 1.1, index = 2 },
    }
    piece("RED", { -8, 1.1, -19 }, { 6, 4 })
    piece("BIG", BIG_TRAY, { 6, 4 })
    piece("SMALL", SMALL_TRAY, { 2, 2 })
    Placement.start()
    State.placement._activated = true
    State.placement.turn = 2
end

local function act_tick(n)
    for _ = 1, n or 10 do
        local w = Bot.tick()
        if w ~= "searching" then
            return w
        end
    end
    return "searching"
end

---Step parked Wait.time registrations until `pred()` or the queue is empty;
---returns the number of steps and the seconds they stood for.
local function step_until(pred, cap)
    local steps, secs = 0, 0
    for _ = 1, cap or 400 do
        if pred and pred() then
            break
        end
        if _tts_mock.wait_time_pending() == 0 then
            break
        end
        secs = secs + (_tts_mock.wait_time_seconds(1) or 0)
        _tts_mock.wait_time_step()
        steps = steps + 1
    end
    return steps, secs
end

local function d3(a, b)
    local dx, dy, dz = a.x - b.x, a.y - b.y, a.z - b.z
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

before_each(function()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    Terrain.reset()
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    Bot._carrying = nil
    Bot._bidding = nil
    Bot._last_carry = nil
    Bot._last_bid = nil
    Bot._placement_plan = nil
    Bot._watch = nil
    Bot._cooldown = 0
    objs = {}
    saved_globals = { onObjectDrop = _G.onObjectDrop, onObjectPickUp = _G.onObjectPickUp }
    _G.getObjectFromGUID = function(g) -- luacheck: ignore 122
        local o = objs[g]
        if o and o.destroyed then
            return nil
        end
        return o
    end
    _G.printToAll = function() end -- luacheck: ignore 122
end)

after_each(function()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    _G.onObjectDrop = saved_globals.onObjectDrop -- luacheck: ignore 122
    _G.onObjectPickUp = saved_globals.onObjectPickUp -- luacheck: ignore 122
    Bot._bidding = nil
    State.bot_players = {}
    State.pending_decision = nil
    _tts_mock.restore()
end)

-- =========================================================================
describe("S98 F1 -- the carry is a visible flight", function()
    it("no snap: every write is a small step, no setPositionSmooth, ~1.5 s of FLY_TICK_S ticks", function()
        terrain_turn()
        _tts_mock.wait_time_defer(true)
        assert.are.equal("acted", act_tick())
        local target = Bot._carrying.target
        local tick_secs = {}
        local steps = 0
        for _ = 1, 400 do
            if Bot._carrying == nil or Bot._carrying.phase ~= "flight" then
                break
            end
            table.insert(tick_secs, _tts_mock.wait_time_seconds(1))
            _tts_mock.wait_time_step()
            steps = steps + 1
        end
        local o = objs.BIG
        for _, c in ipairs(o.calls) do
            -- catches: the old setPositionSmooth(..., false, true) fast lift
            assert.are_not.equal("smooth", c)
        end
        local flight_s = 0
        for _, s in ipairs(tick_secs) do
            assert.are.equal(Bot.FLY_TICK_S, s)
            flight_s = flight_s + s
        end
        -- catches: an instant (or 0.3 s) flight
        assert.is_true(flight_s >= 1.3 and flight_s <= 1.7, "flight lasted " .. flight_s .. " s")
        local w = o.writes
        assert.is_true(#w >= 40, "#writes " .. #w)
        local prev = { x = BIG_TRAY[1], y = BIG_TRAY[2], z = BIG_TRAY[3] }
        local max_step = 0
        for _, p in ipairs(w) do
            max_step = math.max(max_step, d3(p, prev))
            prev = p
        end
        -- The tray-to-target route is ~21": 1.5 s of eased writes moves well
        -- under 1.5" per write. The old flow moved 3" in ONE write (the drop).
        assert.is_true(max_step < 1.5, "max per-write step " .. max_step)
        -- It ends exactly on the target, and only then is it dropped.
        local last = w[#w]
        assert.are.same({ target[1], target[2], target[3] }, { last.x, last.y, last.z })
        step_until(nil)
        assert.are.equal("accepted", Bot._last_carry.outcome)
        assert.are.equal(steps > 0, true)
    end)

    it("lift in place, travel high, lower onto the target; the yaw turns smoothly during the travel", function()
        terrain_turn()
        objs.BIG.rot.y = 0
        _tts_mock.wait_time_defer(true)
        -- Straight through the door, with the yaw under test.
        assert.is_true(Bot.carry("player2", "BIG", { 0, 0 }, 90))
        step_until(nil)
        local w = objs.BIG.writes
        local target = Bot._last_carry.target
        -- the first writes stay over the tray (the lift)
        local n_lift = math.floor(Bot.CARRY_LIFT_S / Bot.FLY_TICK_S + 0.5)
        for i = 1, n_lift do
            assert.is_near(BIG_TRAY[1], w[i].x, 1e-6)
            assert.is_near(BIG_TRAY[3], w[i].z, 1e-6)
        end
        assert.is_near(math.max(BIG_TRAY[2], target[2]) + Bot.CARRY_LIFT, w[n_lift].y, 1e-6)
        -- the last lower writes stay over the target
        local n_lower = math.floor(Bot.CARRY_LOWER_S / Bot.FLY_TICK_S + 0.5)
        for i = #w - n_lower + 1, #w do
            assert.is_near(target[1], w[i].x, 1e-6)
            assert.is_near(target[3], w[i].z, 1e-6)
        end
        -- the yaw never jumps more than a small step between writes, ends at 90
        local max_dyaw = 0
        for i = 2, #w do
            max_dyaw = math.max(max_dyaw, math.abs(w[i].yaw - w[i - 1].yaw))
        end
        assert.is_true(max_dyaw < 10, "max yaw step " .. max_dyaw)
        assert.are.equal(90, objs.BIG.rot.y)
    end)

    it("locked during the flight, unlocked before the drop, locked again on accept", function()
        terrain_turn()
        local at_drop = nil
        local real_drop = _G.onObjectDrop
        _G.onObjectDrop = function(colour, o) -- luacheck: ignore 122
            at_drop = o.locked
            return real_drop(colour, o)
        end
        _tts_mock.wait_time_defer(true)
        act_tick()
        step_until(nil)
        for i, p in ipairs(objs.BIG.writes) do
            -- catches: a flight on an unlocked (physics) piece
            assert.is_true(p.locked, "write " .. i .. " on a locked piece")
        end
        assert.is_false(at_drop, "unlocked before onObjectDrop")
        assert.are.equal("accepted", Bot._last_carry.outcome)
        assert.is_true(objs.BIG.locked)
    end)

    it("aborted mid-flight (seat flipped): no more writes, home, no drop", function()
        terrain_turn()
        _tts_mock.wait_time_defer(true)
        act_tick()
        for _ = 1, 10 do
            _tts_mock.wait_time_step()
        end
        assert.are.equal("flight", Bot._carrying.phase)
        State.bot_players = {}
        _tts_mock.wait_time_step()
        assert.is_nil(Bot._carrying)
        assert.are.equal("aborted", Bot._last_carry.outcome)
        local n = #objs.BIG.writes
        step_until(nil)
        assert.are.equal(n, #objs.BIG.writes, "the flight stopped")
        assert.are.same(BIG_TRAY, { objs.BIG.pos.x, objs.BIG.pos.y, objs.BIG.pos.z })
        assert.is_nil(State.placement.pending_drop)
    end)

    it("destroyed mid-flight: the handle is never touched again", function()
        terrain_turn()
        _tts_mock.wait_time_defer(true)
        act_tick()
        for _ = 1, 10 do
            _tts_mock.wait_time_step()
        end
        objs.BIG.destroyed = true
        local before = #objs.BIG.calls
        step_until(nil)
        assert.is_nil(Bot._carrying)
        assert.are.equal("destroyed", Bot._last_carry.outcome)
        assert.are.equal(before, #objs.BIG.calls)
    end)

    it("the landing set drifts past the jitter: drift, home, no drop", function()
        terrain_turn()
        local drops = 0
        local real_drop = _G.onObjectDrop
        _G.onObjectDrop = function(...) -- luacheck: ignore 122
            drops = drops + 1
            return real_drop(...)
        end
        objs.BIG.drift = function(q)
            local c = Bot._carrying
            local t = c and c.target
            if t and math.abs(q.x - t[1]) < 1e-9 and math.abs(q.z - t[3]) < 1e-9 and math.abs(q.y - t[2]) < 1e-9 then
                return { x = q.x + 1, y = q.y, z = q.z }
            end
            return q
        end
        act_tick()
        assert.are.equal("drift", Bot._last_carry.outcome)
        assert.are.equal(0, drops)
        assert.are.same(BIG_TRAY, { objs.BIG.pos.x, objs.BIG.pos.y, objs.BIG.pos.z })
    end)

    it("a husk aborted mid-flight goes home UNLOCKED (BOT3-v: the shared pool)", function()
        State.bot_players = { player2 = true }
        State.current_phase = "setup"
        Placement.reset()
        Placement.set_terrain_count(1)
        Placement.start()
        State.placement._activated = true
        State.placement.stage = "husks"
        State.placement.turn = 2
        State.husks = {}
        State.husk_tray = { HA = { position = { x = -20, y = 1, z = 0 }, rotation_y = 0 } }
        piece("HA", { -20, 1, 0 }, { 0.8, 0.8 })
        objs.HA.locked = false
        _tts_mock.wait_time_defer(true)
        assert.is_true(Bot.carry("player2", "HA", { 9, 9 }, 0))
        for _ = 1, 5 do
            _tts_mock.wait_time_step()
        end
        assert.is_true(objs.HA.locked, "locked for the flight")
        State.bot_players = {}
        step_until(nil)
        assert.are.equal("aborted", Bot._last_carry.outcome)
        assert.are.same({ -20, 1, 0 }, { objs.HA.pos.x, objs.HA.pos.y, objs.HA.pos.z })
        -- catches: the flight's lock left on a husk sent home
        assert.is_false(objs.HA.locked)
    end)

    it("CARRY_TICK_CAP outlasts the slowest healthy carry", function()
        local worst = Bot.CARRY_FLIGHT_TIMEOUT
            + Bot.CARRY_LIFT_S
            + Bot.CARRY_TRAVEL_S
            + Bot.CARRY_LOWER_S
            + Bot.CARRY_MIN_SETTLE
            + Bot.CARRY_SETTLE_TIMEOUT
        assert.is_true(Bot.CARRY_TICK_CAP * Bot.TICK_SECONDS > worst)
    end)
end)

-- =========================================================================
local RITES = "Rites of Might" -- channel 2: a non-unit card the bot bids with
local HEAL = "Healing Light"

---The bot (Blue, player2) holds RITES as a physical card in its hand; the
---shared bid zone sits at the battlefield centre.
local function bid_world()
    State.players.player2.color = "Blue"
    State.players.player2.hand = { RITES, HEAL }
    State.bot_players = { player2 = true }
    local zone = {
        getGUID = function()
            return "s98zone"
        end,
        getPosition = function()
            return { x = 0, y = 1.5, z = 0 }
        end,
    }
    local card = { type = "Card", locked = false, destroyed = false, writes = {}, rot_writes = {} }
    card.pos = { x = 6, y = 3, z = 21 } -- Blue's hand
    card.rot = { x = 0, y = 180, z = 0 } -- face-up in the hand
    card.getGUID = function()
        return "s98bid"
    end
    card.getName = function()
        return RITES
    end
    card.getData = function()
        return { Nickname = RITES }
    end
    card.getPosition = function()
        return { x = card.pos.x, y = card.pos.y, z = card.pos.z }
    end
    card.getRotation = function()
        return { x = card.rot.x, y = card.rot.y, z = card.rot.z }
    end
    card.setRotation = function(r)
        card.rot = { x = r.x or r[1], y = r.y or r[2], z = r.z or r[3] }
        table.insert(card.rot_writes, card.rot.z)
    end
    card.setPosition = function(p)
        card.pos = { x = p.x or p[1], y = p.y or p[2], z = p.z or p[3] }
        table.insert(
            card.writes,
            { x = card.pos.x, y = card.pos.y, z = card.pos.z, face_z = card.rot.z, locked = card.locked }
        )
    end
    card.setPositionSmooth = function()
        error("no smooth move on the bid card")
    end
    card.setLock = function(b)
        card.locked = b
    end
    card.isDestroyed = function()
        return card.destroyed
    end
    Bridge._card_owners.s98bid = "player2"
    stub(Bridge, "_bid_zone_guids", { player1 = "s98zone", player2 = "s98zone" })
    stub(Bridge, "highlight_bid_zone", function() end)
    stub(Bridge, "conceal_bid_card", function() end)
    objs.s98zone = zone
    objs.s98bid = card
    stub(
        _G,
        "Player",
        setmetatable({}, {
            __index = function(_, colour)
                return {
                    getHandObjects = function()
                        return (colour == "Blue" and not card.destroyed) and { card } or {}
                    end,
                }
            end,
        })
    )
    return card
end

local function setup_bid_prompt()
    local got = {}
    State.set_pending_decision({
        type = "setup_bid",
        player_key = "player2",
        context = {},
        callback = function(choice)
            table.insert(got, choice)
        end,
    })
    return got
end

local function a_footprint(x0, z0, x1, z1)
    return Geometry.make_footprint(
        { { { x0, z0 }, { x1, z0 }, { x1, z1 }, { x0, z1 } } },
        { (x0 + x1) / 2, (z0 + z1) / 2 },
        0
    )
end

describe("S98 F2 -- the bot's bid card is seen", function()
    -- S107 (amended): key "bid_stake" bids by the stake of going first
    -- (PP.bid_card, spec/s107_round_plan_spec.lua); the M6 habit rule pinned
    -- here is the key-off answer.
    before_each(function()
        Bot.TUNE_OFF = { player1 = { bid_stake = true }, player2 = { bid_stake = true } }
    end)
    after_each(function()
        Bot.TUNE_OFF = {}
    end)

    local saved_pace
    before_each(function()
        Bot._answer_counts = {}
        Bot.stop()
        Bot.start()
        Bot.stop()
        State.set_bot_driving(true)
        saved_pace = Bot.PACE_TICKS
        Bot.PACE_TICKS = 0
        UI_Decision.hide()
        stub(UI_Engine, "update", function() end)
    end)
    after_each(function()
        Bot.PACE_TICKS = saved_pace
        State.set_bot_driving(false)
    end)

    it(
        "face-down on every write, lands on open ground on its own half, confirmed only after BID_SHOW_S, once",
        function()
            local card = bid_world()
            -- A piece over Blue's first-choice spot (0, 5) and its two neighbours.
            State.terrain_pieces = { { guid = "T1", footprint = a_footprint(-1, 3.5, 1, 6.5) } }
            local got = setup_bid_prompt()
            local entered = 0
            local real_enter = onObjectEnterZone
            stub(_G, "onObjectEnterZone", function(...)
                entered = entered + 1
                return real_enter(...)
            end)
            local acts = 0
            local real_act = Bot._act
            stub(Bot, "_act", function(...)
                acts = acts + 1
                return real_act(...)
            end)
            _tts_mock.wait_time_defer(true)
            assert.are.equal("acted", Bot.tick())
            assert.is_not_nil(Bot._bidding)
            -- In flight: the driver waits and nothing is confirmed.
            assert.are.equal("bidding", Bot.tick())
            assert.are.equal(0, #got)
            step_until(function()
                return entered > 0
            end)
            assert.are.equal(1, entered, "the zone event fired on landing")
            assert.are.equal(0, #got, "not confirmed the moment it lands")
            -- On show: the driver keeps waiting and never answers again.
            local _, shown = step_until(function()
                return #got > 0
            end, 200)
            assert.are.equal(1, #got)
            assert.are.equal(RITES, got[1])
            assert.is_true(shown >= Bot.BID_SHOW_S - 1e-9, "on show for " .. shown .. " s")
            for _ = 1, 5 do
                Bot.tick()
            end
            assert.are.equal(1, #got, "resolved exactly once")
            assert.are.equal(1, acts, "the bid was answered once")
            assert.is_nil(Bot._bidding)
            assert.are.equal("confirmed", Bot._last_bid.outcome)
            -- Face-down on EVERY write, never face-up for a frame.
            assert.is_true(#card.writes >= 20, "#writes " .. #card.writes)
            for i, p in ipairs(card.writes) do
                assert.are.equal(180, p.face_z, "write " .. i .. " face-down")
                -- Locked from right after the first write (which takes it out
                -- of the hand) to the landing, so no physics fights the flight.
                if i > 1 then
                    assert.is_true(p.locked, "write " .. i .. " on a locked card")
                end
            end
            for _, z in ipairs(card.rot_writes) do
                assert.are.equal(180, z)
            end
            -- No snap: small steps.
            local prev = { x = 6, y = 3, z = 21 }
            for _, p in ipairs(card.writes) do
                assert.is_true(d3(p, prev) < 1.6, "step " .. d3(p, prev))
                prev = p
            end
            -- The landing: Blue's own half, on the battlefield, off every footprint.
            local land = card.writes[#card.writes]
            assert.is_true(land.z > 0, "Blue's half is +z")
            assert.is_true(math.abs(land.x) <= 7.5 and math.abs(land.z) <= 7.5)
            assert.is_false(
                Geometry.circle_overlaps_footprint(
                    { land.x, land.z },
                    Bot.BID_CARD_RADIUS,
                    State.terrain_pieces[1].footprint
                )
            )
            assert.are.same({ land.x, land.z }, { Bot._last_bid.spot[1], Bot._last_bid.spot[2] })
            assert.is_false(card.locked, "unlocked once down")
        end
    )

    it("the spot is deterministic, near the own edge, and avoids units and the other bid card", function()
        bid_world()
        State.terrain_pieces = {}
        local a = Bot.bid_spot("player2", { 0, 1.5, 0 })
        assert.are.same({ 0, 5 }, { a[1], a[2] })
        local r = Bot.bid_spot("player1", { 0, 1.5, 0 })
        assert.are.same({ 0, -5 }, { r[1], r[2] })
        State.add_test_unit({
            unit_id = "u1",
            owner = "player1",
            card_name = "Knight of Astaris",
            position = { 0, 1, 5 },
        })
        local b = Bot.bid_spot("player2", { 0, 1.5, 0 })
        assert.are_not.same({ 0, 5 }, { b[1], b[2] })
        State.units.u1 = nil
        local other = {
            getPosition = function()
                return { x = 0, y = 1.1, z = 5 }
            end,
        }
        Bridge._bid_card_objects.player1 = other
        local c = Bot.bid_spot("player2", { 0, 1.5, 0 })
        Bridge._bid_card_objects.player1 = nil
        assert.are_not.same({ 0, 5 }, { c[1], c[2] })
    end)

    it("Bot.stop mid-flight: the card goes back where it was, nothing is confirmed, the latch clears", function()
        local card = bid_world()
        local got = setup_bid_prompt()
        _tts_mock.wait_time_defer(true)
        Bot.tick()
        for _ = 1, 5 do
            _tts_mock.wait_time_step()
        end
        Bot.stop()
        step_until(nil)
        assert.are.equal(0, #got)
        assert.is_nil(Bot._bidding)
        assert.are.equal("aborted", Bot._last_bid.outcome)
        assert.are.same({ 6, 3, 21 }, { card.pos.x, card.pos.y, card.pos.z })
        -- S98 fix round (review m5a): back in the hand UNLOCKED and FACE-UP as
        -- it left (a locked card cannot be picked up by a player).
        assert.is_false(card.locked, "unlocked")
        assert.are.same({ 0, 180, 0 }, { card.rot.x, card.rot.y, card.rot.z })
    end)

    it("the decision answered elsewhere during the show: no second answer", function()
        bid_world()
        local got = setup_bid_prompt()
        _tts_mock.wait_time_defer(true)
        Bot.tick()
        local entered = false
        local real_enter = onObjectEnterZone
        stub(_G, "onObjectEnterZone", function(...)
            entered = true
            return real_enter(...)
        end)
        step_until(function()
            return entered
        end)
        State.resolve_decision(HEAL) -- a human / a driver answered it
        step_until(nil)
        assert.are.same({ HEAL }, got)
        assert.are.equal("stale", Bot._last_bid.outcome)
        assert.is_nil(Bot._bidding)
    end)

    it("a leaked bid latch is dropped after BID_TICK_CAP ticks", function()
        bid_world()
        local d = { type = "setup_bid", player_key = "player2", context = {} }
        State.pending_decision = d
        Bot._bidding = { token = {}, pk = "player2", decision = d, ticks = 0 }
        -- A cooldown keeps the abandoning tick from bidding again in the same
        -- tick, so what the abandon itself did can be read.
        Bot._cooldown = 5
        for _ = 1, Bot.BID_TICK_CAP do
            assert.are.equal("bidding", Bot.tick())
        end
        assert.are_not.equal("bidding", Bot.tick())
        assert.is_nil(Bot._bidding)
        assert.are.equal("abandoned", Bot._last_bid.outcome)
        State.pending_decision = nil
    end)

    it("the initiative bid takes the same door and is counted once, after the confirm", function()
        local card = bid_world()
        State.players.player2.mastery = 4
        State.players.player1.mastery = 10
        State.players.player2.hand = { HEAL, RITES }
        State.initiative = "player1"
        Bidding.start_initiative_bid(function() end)
        assert.are.equal("initiative_bid_challenger", State.pending_decision.type)
        _tts_mock.wait_time_defer(true)
        assert.are.equal("acted", Bot.tick())
        assert.is_nil(Bot._answer_counts.m6_bid_challenger_normal, "not counted before the confirm")
        step_until(function()
            return Bot._bidding == nil
        end)
        assert.are.equal("initiative_bid_holder", State.pending_decision and State.pending_decision.type)
        assert.are.equal(1, Bot._answer_counts.m6_bid_challenger_normal)
        assert.is_true(card.writes[#card.writes].z > 0)
    end)
end)

-- =========================================================================
describe("S98 F3 -- the reveal is readable", function()
    it("REVEAL_PAUSE_SECONDS is 3", function()
        assert.are.equal(3, Bidding.REVEAL_PAUSE_SECONDS)
    end)
end)

-- =========================================================================
-- S98 fix round. Live (TTS ~28 fps): a Wait.time(0.03) step is ~36 ms, and
-- the terrain search ran one slice per 0.5 s tick (136 s, once 525 s, for
-- the last piece, nothing on screen).

---Park every Wait.frames registration (the mock runs them inline) so a spec
---can step frames one at a time.
local frame_q = {}
local function defer_frames()
    frame_q = {}
    stub(Wait, "frames", function(fn)
        table.insert(frame_q, fn)
    end)
end

---Fire the parked frames, `n` rounds (a callback that re-registers lands in
---the next round, as in TTS). Returns the callbacks fired.
local function step_frames(n)
    local fired = 0
    for _ = 1, n or 1 do
        local due = frame_q
        frame_q = {}
        if #due == 0 then
            break
        end
        for _, f in ipairs(due) do
            fired = fired + 1
            f()
        end
    end
    return fired
end

---Count Placement.validate_terrain_placement calls.
local function spy_validator()
    local spy = { n = 0 }
    local real = Placement.validate_terrain_placement
    stub(Placement, "validate_terrain_placement", function(...)
        spy.n = spy.n + 1
        return real(...)
    end)
    return spy
end

---Capture the red (failure-colour) chat lines.
local function red_lines()
    local lines = {}
    stub(_G, "printToAll", function(msg, colour)
        if type(colour) == "table" and colour.r == 1 and colour.g == 0.4 then
            table.insert(lines, tostring(msg))
        end
    end)
    return lines
end

describe("S98 fix 1 -- the terrain search advances every frame", function()
    before_each(function()
        Bot._terrain_search = nil
        Bot._search_driver = nil
    end)
    after_each(function()
        Bot._terrain_search = nil
        Bot._search_driver = nil
    end)

    it("the tick only waits; frames do the work, at most TERRAIN_FRAME_BUDGET calls each; same points", function()
        terrain_turn()
        local sync = Bot.terrain_points("BIG", Bot.TERRAIN_KEEP)
        assert.is_true(#sync > 0, "PRECONDITION: the piece has legal points")
        defer_frames()
        local spy = spy_validator()
        -- A budget well under the search's size, so a frame that ignores it shows.
        local saved_budget = Bot.TERRAIN_FRAME_BUDGET
        Bot.TERRAIN_FRAME_BUDGET = 10
        assert.are.equal("searching", Bot.tick())
        -- catches: the tick still driving a slice itself
        assert.are.equal(0, spy.n, "the tick validates nothing")
        assert.is_not_nil(Bot._search_driver)
        local frames, max_per, prep_frames = 0, 0, 0
        while Bot._search_driver and frames < 5000 do
            local before = spy.n
            step_frames(1)
            frames = frames + 1
            max_per = math.max(max_per, spy.n - before)
            if spy.n == before then
                prep_frames = prep_frames + 1
            end
        end
        Bot.TERRAIN_FRAME_BUDGET = saved_budget
        assert.is_true(Bot._terrain_search.done)
        assert.is_true(spy.n > 10, "PRECONDITION: the search outgrows one frame: " .. spy.n)
        -- catches: a frame running the whole search (a hitch) or a budget ignored
        assert.is_true(max_per <= 10, "max calls in one frame " .. max_per)
        -- catches: the preparation stages folded into one frame
        assert.is_true(prep_frames >= 2, "probe and lattice frames validate nothing: " .. prep_frames)
        assert.are.same(sync, Bot._terrain_search.out, "the frame-driven search keeps the synchronous points")
        -- One tick of "searching" in all: the next acts on the finished search.
        assert.are.equal("acted", Bot.tick())
    end)

    it("many frames between two ticks: the whole search costs ONE searching tick", function()
        terrain_turn()
        defer_frames()
        local words = {}
        for _ = 1, 50 do
            local w = Bot.tick()
            table.insert(words, w)
            if w ~= "searching" then
                break
            end
            step_frames(30) -- ~1 s at 30 fps between two 0.5 s ticks
        end
        assert.are.same({ "searching", "acted" }, words)
    end)

    it("Bot.stop, a seat flip or a new placement kills the driver: no more search work", function()
        for _, kill in ipairs({ "stop", "flip", "placement" }) do
            Bot._terrain_search = nil
            Bot._search_driver = nil
            terrain_turn()
            defer_frames()
            local spy = spy_validator()
            Bot.tick()
            step_frames(1) -- the probe frame
            assert.is_not_nil(Bot._search_driver, kill .. ": PRECONDITION: the driver runs")
            if kill == "stop" then
                Bot.stop()
            elseif kill == "flip" then
                State.bot_players = {}
            else
                State.placement = { stage = "terrain_1" }
            end
            local before = spy.n
            step_frames(50)
            assert.are.equal(before, spy.n, kill .. ": no search work after the kill")
            assert.are.equal(0, #frame_q, kill .. ": the chain ended")
            assert.is_nil(Bot._search_driver, kill)
        end
    end)

    it("a fault in a frame: one red line, the search ends with what it kept, the tick moves on", function()
        terrain_turn()
        defer_frames()
        local lines = red_lines()
        local real = Bot.terrain_search_prepare
        local n = 0
        stub(Bot, "terrain_search_prepare", function(st)
            n = n + 1
            if n == 2 then
                error("spec: a broken lattice")
            end
            return real(st)
        end)
        assert.are.equal("searching", Bot.tick())
        step_frames(10)
        assert.are.equal(1, #lines)
        assert.is_truthy(lines[1]:find("failed on its terrain search", 1, true), lines[1])
        assert.is_true(Bot._terrain_search.done)
        assert.is_nil(Bot._search_driver)
        assert.are_not.equal("searching", Bot.tick())
    end)

    it("a driver whose frames never come is replaced after SEARCH_DRIVER_IDLE_TICKS ticks", function()
        terrain_turn()
        defer_frames()
        assert.are.equal("searching", Bot.tick())
        local first = Bot._search_driver
        local dead_chain = frame_q
        frame_q = {} -- the chain died (a fault no pcall caught)
        for _ = 1, Bot.SEARCH_DRIVER_IDLE_TICKS do
            assert.are.equal("searching", Bot.tick())
        end
        assert.are_not.equal(first, Bot._search_driver, "re-armed")
        assert.are.equal(1, #frame_q)
        -- and the old chain, were its frame to come after all, does nothing
        dead_chain[1]()
        assert.are.equal(0, first.frames)
    end)
end)

describe("S98 fix 2 -- the flight is timed by the game clock and knows another writer", function()
    it("at 4 fps the carry still lasts its stated length (Time.time), not 50 frames", function()
        terrain_turn()
        local clock = { time = 100 }
        stub(_G, "Time", clock)
        _tts_mock.wait_time_defer(true)
        assert.are.equal("acted", act_tick())
        -- S98 round 2: the clock runs, so the flight writes per frame (parked
        -- AFTER the tick: the terrain search driver's frames stay inline).
        _tts_mock.wait_frames_defer(true)
        local target = Bot._carrying.target
        local frames = 0
        while Bot._carrying and Bot._carrying.phase == "flight" and frames < 400 do
            clock.time = clock.time + 0.25
            _tts_mock.wait_time_step()
            frames = frames + 1
        end
        local stated = Bot.CARRY_LIFT_S + Bot.CARRY_TRAVEL_S + Bot.CARRY_LOWER_S
        -- catches: write-counted legs (50 frames = 12.5 s at 4 fps)
        assert.is_true(frames * 0.25 >= stated - 1e-9, "not shorter than stated: " .. frames)
        assert.is_true(frames * 0.25 <= stated + 0.5 + 1e-9, "not longer than stated: " .. frames)
        local w = objs.BIG.writes
        assert.are.same({ target[1], target[2], target[3] }, { w[#w].x, w[#w].y, w[#w].z })
        step_until(nil)
        assert.are.equal("accepted", Bot._last_carry.outcome)
    end)

    it("a late frame is caught up: the legs keep their planned starts", function()
        terrain_turn()
        local clock = { time = 0 }
        stub(_G, "Time", clock)
        _tts_mock.wait_time_defer(true)
        _tts_mock.wait_frames_defer(true) -- S98 round 2: the clock runs, so frames
        assert.is_true(Bot.carry("player2", "BIG", { 0, 0 }, 0))
        clock.time = 1.0 -- one 1 s hitch: the lift is over, the travel 0.7 / 0.9 in
        _tts_mock.wait_time_step()
        _tts_mock.wait_time_step()
        local w = objs.BIG.writes
        -- the frame after the hitch ends the lift; the next is far into the travel
        local lifted, into = w[#w - 1], w[#w]
        assert.is_near(BIG_TRAY[1], lifted.x, 1e-6)
        assert.is_true(math.abs(into.x - BIG_TRAY[1]) > 0.5 * math.abs(BIG_TRAY[1]), "caught up: x " .. into.x)
    end)

    it("a non-positive FLY_TICK_S still flies and ends", function()
        local saved_tick = Bot.FLY_TICK_S
        Bot.FLY_TICK_S = 0
        terrain_turn()
        local ok = pcall(act_tick)
        Bot.FLY_TICK_S = saved_tick
        assert.is_true(ok)
        assert.are.equal("accepted", Bot._last_carry.outcome)
        assert.are.equal(50, #objs.BIG.writes)
    end)

    it("another writer moves the piece mid-flight: the flight stops quietly, taken, a husk unlocked", function()
        State.bot_players = { player2 = true }
        State.current_phase = "setup"
        Placement.reset()
        Placement.set_terrain_count(1)
        Placement.start()
        State.placement._activated = true
        State.placement.stage = "husks"
        State.placement.turn = 2
        State.husks = {}
        State.husk_tray = { HA = { position = { x = -20, y = 1, z = 0 }, rotation_y = 0 } }
        piece("HA", { -20, 1, 0 }, { 0.8, 0.8 })
        objs.HA.locked = false
        _tts_mock.wait_time_defer(true)
        assert.is_true(Bot.carry("player2", "HA", { 9, 9 }, 0))
        for _ = 1, 5 do
            _tts_mock.wait_time_step()
        end
        objs.HA.pos = { x = 3, y = 1, z = 3 } -- somebody else's setPosition
        local n = #objs.HA.writes
        step_until(nil)
        assert.are.equal(n, #objs.HA.writes, "no write after the other writer")
        assert.are.same({ 3, 1, 3 }, { objs.HA.pos.x, objs.HA.pos.y, objs.HA.pos.z }, "left where they put it")
        assert.is_nil(Bot._carrying)
        assert.are.equal("taken", Bot._last_carry.outcome)
        assert.is_false(objs.HA.locked)
    end)

    it("a slow frame rate never trips CARRY_TICK_CAP while the flight still moves (1 frame a tick)", function()
        terrain_turn()
        _tts_mock.wait_time_defer(true) -- the mock clock is frozen: 50 writes, one a tick
        assert.are.equal("acted", act_tick())
        for _ = 1, 200 do
            if not Bot._carrying then
                break
            end
            _tts_mock.wait_time_step()
            Bot.tick()
        end
        -- catches: the cap counting flight ticks (50 > CARRY_TICK_CAP 20)
        assert.are.equal("accepted", Bot._last_carry.outcome)
    end)
end)

describe("S98 fix 2/3 -- every bid exit puts the card back", function()
    -- S107 (amended): key "bid_stake" bids by the stake of going first
    -- (PP.bid_card, spec/s107_round_plan_spec.lua); the M6 habit rule pinned
    -- here is the key-off answer.
    before_each(function()
        Bot.TUNE_OFF = { player1 = { bid_stake = true }, player2 = { bid_stake = true } }
    end)
    after_each(function()
        Bot.TUNE_OFF = {}
    end)

    local saved_pace
    before_each(function()
        Bot._answer_counts = {}
        Bot.stop()
        Bot.start()
        Bot.stop()
        State.set_bot_driving(true)
        saved_pace = Bot.PACE_TICKS
        Bot.PACE_TICKS = 0
        UI_Decision.hide()
        UI_Decision.reset_pending_confirms()
        stub(UI_Engine, "update", function() end)
    end)
    after_each(function()
        Bot.PACE_TICKS = saved_pace
        State.set_bot_driving(false)
        UI_Decision.reset_pending_confirms()
        Bridge._bid_card_objects.player1 = nil
        Bridge._bid_card_objects.player2 = nil
    end)

    local function back_in_hand(card, why)
        assert.is_false(card.locked, why .. ": unlocked")
        assert.are.equal(0, card.rot.z, why .. ": face-up")
        assert.are.same({ 6, 3, 21 }, { card.pos.x, card.pos.y, card.pos.z }, why .. ": in the hand")
    end

    it("a 1-frame-a-tick bid (34 writes > BID_TICK_CAP) is confirmed, never abandoned", function()
        local card = bid_world()
        local got = setup_bid_prompt()
        _tts_mock.wait_time_defer(true)
        assert.are.equal("acted", Bot.tick())
        for _ = 1, 100 do
            if #got > 0 or not Bot._bidding then
                break
            end
            _tts_mock.wait_time_step()
            Bot.tick()
        end
        -- catches: the review's low-fps scenario (abandoned, the card frozen locked)
        assert.are.same({ RITES }, got)
        assert.are.equal("confirmed", Bot._last_bid.outcome)
        assert.is_false(card.locked)
    end)

    it("at 4 fps (Time.time) the bid flight lasts its stated ~1 s", function()
        bid_world()
        local got = setup_bid_prompt()
        local clock = { time = 7 }
        stub(_G, "Time", clock)
        _tts_mock.wait_time_defer(true)
        _tts_mock.wait_frames_defer(true) -- S98 round 2: the clock runs, so frames
        assert.are.equal("acted", Bot.tick())
        local frames = 0
        while Bot._bidding and Bot._bidding.phase == "flight" and frames < 200 do
            clock.time = clock.time + 0.25
            _tts_mock.wait_time_step()
            frames = frames + 1
        end
        local stated = Bot.BID_LIFT_S + Bot.BID_TRAVEL_S + Bot.BID_LOWER_S
        assert.is_true(frames * 0.25 >= stated - 1e-9 and frames * 0.25 <= stated + 0.5 + 1e-9, "frames " .. frames)
        step_until(function()
            return #got > 0
        end)
        assert.are.same({ RITES }, got)
    end)

    it("stale mid-flight (the decision replaced): back in the hand, unlocked, face-up", function()
        local card = bid_world()
        setup_bid_prompt()
        _tts_mock.wait_time_defer(true)
        Bot.tick()
        for _ = 1, 5 do
            _tts_mock.wait_time_step()
        end
        assert.is_true(card.locked, "PRECONDITION: in flight, locked")
        State.pending_decision = nil -- a reset / a driver / a reload re-raise
        step_until(nil)
        assert.are.equal("stale", Bot._last_bid.outcome)
        back_in_hand(card, "stale")
    end)

    it("abandoned mid-flight by the tick's cap: back in the hand, no further writes", function()
        local card = bid_world()
        setup_bid_prompt()
        _tts_mock.wait_time_defer(true)
        Bot.tick()
        for _ = 1, 5 do
            _tts_mock.wait_time_step()
        end
        local bd = Bot._bidding
        bd.ticks = Bot.BID_TICK_CAP
        bd.seen_writes = bd.fl.writes -- no progress since the last tick
        Bot._cooldown = 5
        Bot.tick()
        assert.are.equal("abandoned", Bot._last_bid.outcome)
        local n = #card.writes
        step_until(nil)
        assert.are.equal(n, #card.writes, "the flight stopped")
        back_in_hand(card, "abandoned")
    end)

    it("aborted after TTS's OWN zone event in the descent: confirm and slot cleared, card home", function()
        local card = bid_world()
        local got = setup_bid_prompt()
        local smooth_to = nil
        card.setPositionSmooth = function(p)
            smooth_to = { p.x or p[1], p.y or p[2], p.z or p[3] }
            card.pos = { x = smooth_to[1], y = smooth_to[2], z = smooth_to[3] }
        end
        stub(Bridge, "_hand_zone_guids", { player1 = "s98hand1", player2 = "s98hand" })
        objs.s98hand = {
            getPosition = function()
                return { x = 6, y = 3, z = 21 }
            end,
        }
        -- TTS fires its own onObjectEnterZone once the falling card is inside
        -- the 4"-tall trigger (y <= 3.5), a few frames before the bot's.
        local real_set = card.setPosition
        local tts_fired = false
        card.setPosition = function(p)
            real_set(p)
            if not tts_fired and card.pos.y <= 3.5 and card.pos.z > 0 and card.pos.z < 10 then
                tts_fired = true
                onObjectEnterZone(objs.s98zone, card)
            end
        end
        _tts_mock.wait_time_defer(true)
        Bot.tick()
        step_until(function()
            return tts_fired
        end)
        assert.is_true(tts_fired, "PRECONDITION: the trigger fired mid-descent")
        assert.are.equal("flight", Bot._bidding.phase, "PRECONDITION: still in the flight")
        assert.is_true(UI_Decision.is_bid_confirm_active(), "PRECONDITION: the confirm is up")
        State.bot_players = {} -- the seat flips to the human
        step_until(nil)
        assert.are.equal("aborted", Bot._last_bid.outcome)
        -- catches review m2 / drift 5: a human confirming a card back in its hand
        assert.is_false(UI_Decision.is_bid_confirm_active(), "the confirm is gone")
        assert.is_nil(Bridge._bid_card_objects.player2, "the slot is clear")
        assert.is_false(card.locked)
        assert.are.equal(0, card.rot.z, "face-up")
        assert.are.same({ 6, 3, 21 }, smooth_to, "sent to the hand")
        assert.are.equal(0, #got, "nothing confirmed")
        assert.are.equal("setup_bid", State.pending_decision and State.pending_decision.type)
    end)

    it("the zone event throws: one red failed-on line, the card back in the hand", function()
        local card = bid_world()
        local got = setup_bid_prompt()
        local lines = red_lines()
        stub(_G, "onObjectEnterZone", function()
            error("spec: the zone handler broke")
        end)
        _tts_mock.wait_time_defer(true)
        Bot.tick()
        step_until(nil)
        assert.are.equal("failed", Bot._last_bid.outcome)
        assert.is_nil(Bot._bidding)
        assert.are.equal(1, #lines)
        assert.is_truthy(lines[1]:find("failed on setup_bid", 1, true), lines[1])
        assert.are.equal(0, #got)
        back_in_hand(card, "failed")
    end)

    it("the confirm throws: one red line, the dialog dismissed, the card back", function()
        local card = bid_world()
        local got = setup_bid_prompt()
        local lines = red_lines()
        local real_confirm = UI_Decision.resolve_bid_confirm
        stub(UI_Decision, "resolve_bid_confirm", function(choice)
            if choice == "confirm" then
                error("spec: the confirm broke")
            end
            return real_confirm(choice)
        end)
        _tts_mock.wait_time_defer(true)
        Bot.tick()
        step_until(nil)
        assert.are.equal("failed", Bot._last_bid.outcome)
        assert.are.equal(1, #lines)
        assert.is_truthy(lines[1]:find("failed on setup_bid", 1, true), lines[1])
        assert.is_false(UI_Decision.is_bid_confirm_active())
        assert.is_nil(Bridge._bid_card_objects.player2)
        assert.are.equal(0, #got)
        assert.is_false(card.locked)
        assert.are.equal(0, card.rot.z)
    end)

    it("an aborted initiative bid is never counted (review m5b)", function()
        bid_world()
        State.players.player2.mastery = 4
        State.players.player1.mastery = 10
        State.players.player2.hand = { HEAL, RITES }
        State.initiative = "player1"
        Bidding.start_initiative_bid(function() end)
        _tts_mock.wait_time_defer(true)
        assert.are.equal("acted", Bot.tick())
        assert.is_not_nil(Bot._bidding and Bot._bidding.count, "PRECONDITION: the count was deferred")
        -- The acceptance probe would say yes: only the outcome may refuse the count.
        Bot._bidding.count.read = function()
            return true
        end
        for _ = 1, 3 do
            _tts_mock.wait_time_step()
        end
        Bot.stop()
        step_until(nil)
        assert.are.equal("aborted", Bot._last_bid.outcome)
        assert.is_nil(Bot._answer_counts.m6_bid_challenger_normal)
    end)

    it("another writer takes the card mid-flight: taken, unlocked, left there, the latch clear", function()
        local card = bid_world()
        local got = setup_bid_prompt()
        _tts_mock.wait_time_defer(true)
        Bot.tick()
        for _ = 1, 5 do
            _tts_mock.wait_time_step()
        end
        card.pos = { x = -4, y = 1.1, z = 12 } -- somebody else's setPosition
        local n = #card.writes
        step_until(nil)
        assert.are.equal("taken", Bot._last_bid.outcome)
        assert.is_nil(Bot._bidding)
        assert.are.equal(n, #card.writes)
        assert.is_false(card.locked)
        assert.are.same({ -4, 1.1, 12 }, { card.pos.x, card.pos.y, card.pos.z })
        assert.are.equal(0, #got)
    end)

    it("a card Bidding already recorded as the bid is only unlocked, never pulled back", function()
        local card = bid_world()
        setup_bid_prompt()
        _tts_mock.wait_time_defer(true)
        Bot.tick()
        for _ = 1, 5 do
            _tts_mock.wait_time_step()
        end
        State.players.player2.bid_card = { guid = "s98bid", card_name = RITES }
        State.pending_decision = nil
        local at = { card.pos.x, card.pos.y, card.pos.z }
        step_until(nil)
        assert.are.equal("stale", Bot._last_bid.outcome)
        assert.is_false(card.locked)
        assert.are.same(at, { card.pos.x, card.pos.y, card.pos.z })
    end)
    it("stale on show with the slot set but no dialog (a reset took it): the slot cleared, card home", function()
        local card = bid_world()
        setup_bid_prompt()
        local smooth_to = nil
        card.setPositionSmooth = function(p)
            smooth_to = { p.x or p[1], p.y or p[2], p.z or p[3] }
        end
        stub(Bridge, "_hand_zone_guids", { player1 = "s98hand1", player2 = "s98hand" })
        objs.s98hand = {
            getPosition = function()
                return { x = 6, y = 3, z = 21 }
            end,
        }
        _tts_mock.wait_time_defer(true)
        Bot.tick()
        step_until(function()
            return Bot._bidding and Bot._bidding.phase == "show"
        end)
        assert.is_not_nil(Bridge._bid_card_objects.player2, "PRECONDITION: stored")
        UI_Decision.reset_pending_confirms()
        State.pending_decision = nil
        step_until(nil)
        assert.are.equal("stale", Bot._last_bid.outcome)
        assert.is_nil(Bridge._bid_card_objects.player2)
        assert.are.same({ 6, 3, 21 }, smooth_to)
        assert.are.equal(0, card.rot.z)
        assert.is_false(card.locked)
    end)
end)

describe("S98 fix 3/6 -- Bot.bid_spot", function()
    it("a destroyed stored card of the other seat is never read (m3)", function()
        bid_world()
        State.terrain_pieces = {}
        local reads = 0
        Bridge._bid_card_objects.player1 = {
            isDestroyed = function()
                return true
            end,
            getPosition = function()
                reads = reads + 1
                return { x = 0, y = 1.1, z = 5 }
            end,
        }
        local s = Bot.bid_spot("player2", { 0, 1.5, 0 })
        Bridge._bid_card_objects.player1 = nil
        assert.are.equal(0, reads)
        assert.are.same({ 0, 5 }, { s[1], s[2] })
    end)

    it("every spot blocked by a unit: the least-overlapping spot off terrain", function()
        bid_world()
        State.terrain_pieces = {}
        local i = 0
        for _, row in ipairs(Bot.BID_SPOT_ROWS) do
            for _, col in ipairs(Bot.BID_SPOT_COLS) do
                i = i + 1
                -- one unit a spot; the one by (2.5, 3) sits 1.5" further off
                local off = (row == 3 and col == 2.5) and 1.5 or 0
                State.add_test_unit({
                    unit_id = "b" .. i,
                    owner = "player1",
                    card_name = "Knight of Astaris",
                    position = { col + off, 1, row },
                })
            end
        end
        local s = Bot.bid_spot("player2", { 0, 1.5, 0 })
        assert.are.same({ 2.5, 3 }, { s[1], s[2] })
    end)

    it("every spot on terrain: nil, and the bid falls back to the instant name resolve", function()
        local saved_pace = Bot.PACE_TICKS
        Bot.PACE_TICKS = 0
        State.set_bot_driving(true)
        local card = bid_world()
        State.terrain_pieces = { { guid = "T", footprint = a_footprint(-9, -9, 9, 9) } }
        assert.is_nil(Bot.bid_spot("player2", { 0, 1.5, 0 }))
        local got = setup_bid_prompt()
        Bot.tick()
        Bot.PACE_TICKS = saved_pace
        State.set_bot_driving(false)
        assert.are.same({ RITES }, got)
        assert.are.equal(0, #card.writes, "never flown into a terrain collider")
        assert.is_nil(Bot._bidding)
    end)
end)

describe("S98 fix 4 -- the bot waits for a standee in motion", function()
    it("animating while Bridge.any_standee_in_motion(): no cooldown, no watchdog tick; capped", function()
        local moving = true
        stub(Bridge, "any_standee_in_motion", function()
            return moving
        end)
        Bot._animating_ticks = 0
        Bot._cooldown = 1
        Bot._watch = nil
        for _ = 1, Bot.ANIMATING_TICK_CAP do
            assert.are.equal("animating", Bot.tick())
        end
        assert.are.equal(1, Bot._cooldown, "the cooldown waits too")
        assert.is_nil(Bot._watch, "not a watchdog tick")
        -- a leaked motion record cannot freeze the bot
        assert.are.equal("cooldown", Bot.tick())
        moving = false
        assert.are_not.equal("animating", Bot.tick())
        assert.are.equal(0, Bot._animating_ticks)
        moving = true
        assert.are.equal("animating", Bot.tick(), "the cap restarts once motion stopped")
        Bot._animating_ticks = 0
    end)
end)

describe("S98 fix 2 -- a save inside a flight", function()
    it("a husk saved mid-carry comes back home and unlocked", function()
        State.bot_players = { player2 = true }
        State.current_phase = "setup"
        Placement.reset()
        Placement.set_terrain_count(1)
        Placement.start()
        State.placement._activated = true
        State.placement.stage = "husks"
        State.placement.turn = 2
        State.husks = {}
        State.husk_tray = { HA = { position = { x = -20, y = 1, z = 0 }, rotation_y = 0 } }
        piece("HA", { -20, 1, 0 }, { 0.8, 0.8 })
        _tts_mock.wait_time_defer(true)
        Bot.carry("player2", "HA", { 9, 9 }, 0)
        for _ = 1, 8 do
            _tts_mock.wait_time_step()
        end
        local rec = Bot.save_fields().bot_flying
        assert.are.same({ kind = "carry", guid = "HA", pk = "player2" }, rec)
        -- the reload: the session (latch, flight) is gone; TTS kept the lock
        _tts_mock.wait_time_defer(false)
        Bot._carrying = nil
        assert.is_true(objs.HA.locked, "PRECONDITION: saved locked in the air")
        Bot.after_load({ bot_flying = rec }, true)
        assert.are.same({ -20, 1, 0 }, { objs.HA.pos.x, objs.HA.pos.y, objs.HA.pos.z })
        assert.is_false(objs.HA.locked)
    end)

    it("a bid card saved mid-flight comes back to the hand, unlocked and face-up", function()
        local card = bid_world()
        setup_bid_prompt()
        State.set_bot_driving(true)
        _tts_mock.wait_time_defer(true)
        Bot.tick()
        for _ = 1, 5 do
            _tts_mock.wait_time_step()
        end
        local rec = Bot.save_fields().bot_flying
        assert.are.same({ kind = "bid", guid = "s98bid", pk = "player2", start = { 6, 3, 21 } }, rec)
        Bot._bidding = nil
        State.set_bot_driving(false)
        assert.is_true(card.locked, "PRECONDITION: saved locked in the air")
        Bot.after_load({ bot_flying = rec }, true)
        assert.is_false(card.locked)
        assert.are.equal(0, card.rot.z)
        assert.are.same({ 6, 3, 21 }, { card.pos.x, card.pos.y, card.pos.z })
        assert.is_nil(Bot.save_fields().bot_flying, "nothing in flight now")
    end)
end)

-- =========================================================================
-- S98 round 2 (owner, on the fluid preview: "I can see individual movement
-- frames"): once the game clock runs the flight writes every FRAME, and the
-- clock alone times it (a count of 30 ms writes would outrun it at 60 fps).
describe("S98 round 2 -- the flight writes every rendered frame", function()
    local function fly_at(dt)
        terrain_turn()
        local clock = { time = 100 }
        stub(_G, "Time", clock)
        _tts_mock.wait_time_defer(true)
        assert.are.equal("acted", act_tick())
        _tts_mock.wait_frames_defer(true)
        local frames, asked = 0, {}
        while Bot._carrying and Bot._carrying.phase == "flight" and frames < 2000 do
            table.insert(asked, _tts_mock.wait_time_seconds(1))
            clock.time = clock.time + dt
            _tts_mock.wait_time_step()
            frames = frames + 1
        end
        return frames, asked
    end

    it("at 60 fps the carry lasts its stated length, a write a frame", function()
        local frames, asked = fly_at(1 / 60)
        local stated = Bot.CARRY_LIFT_S + Bot.CARRY_TRAVEL_S + Bot.CARRY_LOWER_S
        -- catches: the write count (10 + 30 + 10 at 30 ms) timing the legs
        assert.is_true(frames / 60 >= stated - 1 / 60 - 1e-9, "not shorter than stated: " .. frames)
        assert.is_true(frames / 60 <= stated + 2 / 60 + 1e-9, "not longer than stated: " .. frames)
        local per_frame = 0
        for _, s in ipairs(asked) do
            if math.abs(s - 1 / 60) < 1e-9 then
                per_frame = per_frame + 1
            end
        end
        assert.is_true(per_frame >= frames - 2, "a frame per write: " .. per_frame .. " of " .. frames)
        step_until(nil)
        assert.are.equal("accepted", Bot._last_carry.outcome)
    end)

    it("every write moves the piece on, never back", function()
        fly_at(1 / 60)
        local w = objs.BIG.writes
        local function dist(a, b)
            return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2 + (a.z - b.z) ^ 2)
        end
        local travelled = 0
        for i = 2, #w do
            travelled = travelled + dist(w[i - 1], w[i])
        end
        assert.is_near(dist(w[1], w[#w]) <= travelled + 1e-6 and 1 or 0, 1, 0)
        -- no write steps back toward an earlier one within the travel leg
        local to = w[#w]
        for i = 2, #w do
            assert.is_true(math.abs(w[i].x - to.x) <= math.abs(w[i - 1].x - to.x) + 1e-6, "x went back at " .. i)
        end
    end)

    it("the flight reads Bridge's smoothed clock, not raw Time.time", function()
        terrain_turn()
        stub(_G, "Time", { time = 100 }) -- raw clock frozen
        local clk = 100
        stub(Bridge, "_clock_now", function()
            return clk
        end)
        _tts_mock.wait_time_defer(true)
        assert.are.equal("acted", act_tick())
        _tts_mock.wait_frames_defer(true)
        local frames, per_frame = 0, 0
        while Bot._carrying and Bot._carrying.phase == "flight" and frames < 2000 do
            if math.abs((_tts_mock.wait_time_seconds(1) or 0) - 1 / 60) < 1e-9 then
                per_frame = per_frame + 1
            end
            clk = clk + 1 / 60
            _tts_mock.wait_time_step()
            frames = frames + 1
        end
        assert.is_true(per_frame >= frames - 2, "timed and scheduled by Bridge's clock: " .. per_frame)
    end)

    it("FLY_PER_FRAME = false keeps the FLY_TICK_S tick", function()
        stub(Bot, "FLY_PER_FRAME", false)
        local _, asked = fly_at(1 / 60)
        for _, s in ipairs(asked) do
            assert.are_not.equal(1 / 60, s)
        end
    end)
end)
