-- S85 (Stage 3 milestone 3, stage 2): the bot places its own terrain and
-- carries its husks like a hand, and the placement turn gets a seat gate.
--
-- Rulings (delegated defaults, continuing the BOT3 letters):
--   BOT3-n  Bot.terrain_points: probe the piece ONCE where it lies (the OBB
--           fallback when the probe misses), transform it onto a 2" lattice x
--           yaw {0, 90}, sort by score BEFORE validating, keep the first n that
--           Placement.validate_terrain_placement accepts at the point AND at
--           its four +/-0.3" jitters.
--   BOT3-o  Which piece: the largest unplaced piece of the bot's own tray that
--           Placement.check_size_order accepts; none once PIECES_PER_PLAYER
--           of its pieces are down.
--   BOT3-p  Terrain policy: spread -- the smallest estimated rim gap to placed
--           terrain (capped at TERRAIN_GAP_CAP) minus a mild centre pull.
--           "skip terrain" is always the LAST answer. (S239: a proposal now;
--           terrain ends early only by agreement.)
--   BOT3-q  Husk policy: a planned corner fixed at the bot's first placement
--           turn (its home side); legal husk points nearest that corner, the
--           jitters legal too. Corner choice (overturns BOT-j's "the first
--           offered"): the corner with the most husks within HUSK_REACH,
--           nearer first, else the first offered.
--   BOT3-r  The carry: Bot._carrying latch; pickup -> smooth lift -> exact
--           set -> rest (timeout drops anyway) -> onObjectDrop; one pace
--           before the confirm. A refusal is the watchdog's next answer.
--   BOT3-s  Engine: the placement seat gate in Placement._handle_drop.
--
-- Fix round 1 (S85 r2 reviews): F1 the phantom confirm (lock on accept; a
-- pending piece re-dropped goes back to its PENDING spot; confirm_pending
-- cancels a drop whose piece moved away -- engine); F2 the carry waits out
-- every smooth move and abandons a drifted piece; F3 a validation budget; F4
-- every abandoned or un-handled carry goes home; F5 jittered unknown-terrain
-- check; F6 a second piece while one is pending is refused (engine, any
-- turn); F7 a seat flip / Bot.stop aborts the carry; F8 corner = ours minus
-- the opponent's diagonal; F9 drop height and skip-last.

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
local saved_globals

---A stateful stand-in for a TTS terrain piece / husk: positions stick, a drift
---hook can move the exact set somewhere else (settle drift), and it can die.
local function piece(guid, pos, size, opts)
    opts = opts or {}
    local o = { type = "Generic", resting = true, destroyed = false, calls = {}, locked = true }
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
        local q = v(p)
        if o.drift then
            q = o.drift(q)
        end
        o.pos = q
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

local function lines_with(needle)
    local out = {}
    for _, s in ipairs(said) do
        if s:find(needle, 1, true) then
            table.insert(out, s)
        end
    end
    return out
end

local BIG_TRAY = { 8, 1.1, 19 }
local SMALL_TRAY = { 2, 1.1, 19 }

---The bot's (Blue's) terrain turn, reached the way the engine reaches it:
---Placement.start() opens the channel; the tray is two measured pieces.
local function terrain_turn(opts)
    opts = opts or {}
    State.bot_players = opts.no_bot and {} or { player2 = true }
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
    piece("BIG", BIG_TRAY, opts.big_size or { 6, 4 })
    piece("SMALL", SMALL_TRAY, { 2, 2 })
    Placement.start()
    State.placement._activated = true
    State.placement.turn = opts.turn or 2
end

local function husk_turn(opts)
    opts = opts or {}
    State.bot_players = { player2 = true }
    State.current_phase = "setup"
    Placement.reset()
    Placement.set_terrain_count(1)
    Placement.start()
    State.placement._activated = true
    State.placement.stage = "husks"
    State.placement.turn = opts.turn or 2
    State.husks = {}
    State.husk_tray = {
        HA = { position = { x = -20, y = 1, z = 0 }, rotation_y = 0 },
        HB = { position = { x = -20, y = 1, z = 2 }, rotation_y = 0 },
    }
    piece("HA", { -20, 1, 0 }, { 0.8, 0.8 })
    piece("HB", { -20, 1, 2 }, { 0.8, 0.8 })
end

local function corner_xz(i)
    local c = Config.DEPLOYMENT_CORNERS[i]
    return { c[1], c[3] }
end

local function dist2(a, b)
    local dx, dz = a[1] - b[1], a[2] - b[2]
    return math.sqrt(dx * dx + dz * dz)
end

---S98: a drift hook that moves only the FIRST write landing exactly on the
---carry's target (the set that puts the piece down), 1" off in x.
local function landing_drift()
    local first = true
    return function(q)
        local c = Bot._carrying
        local t = c and c.target
        if
            first
            and t
            and math.abs(q.x - t[1]) < 1e-9
            and math.abs(q.y - t[2]) < 1e-9
            and math.abs(q.z - t[3]) < 1e-9
        then
            first = false
            return { x = q.x + 1, y = q.y, z = q.z }
        end
        return q
    end
end

local function jitters(x, z)
    local j = Bot.PLACE_JITTER
    return { { x, z }, { x + j, z }, { x - j, z }, { x, z + j }, { x, z - j } }
end

---S90: tick past the terrain search's staged preparation and its slices
---("searching") to the first tick that does something else; return its word.
local function act_tick(n)
    for _ = 1, n or 10 do
        local w = Bot.tick()
        if w ~= "searching" then
            return w
        end
    end
    return "searching"
end

---S90: drive the driver's search for `item` (its staged preparation, then its
---slices) to the end; true when it ended within `n` calls.
local function search_to_end(item, n)
    for _ = 1, n or 10 do
        if not Bot._terrain_search_pending(item) then
            return true
        end
    end
    return false
end

---Tick until `pred()` or `n` ticks.
local function tick_until(pred, n)
    for _ = 1, n or 30 do
        if pred() then
            return true
        end
        Bot.tick()
    end
    return pred()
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
    objs = {}
    said = {}
    saved_globals = { onObjectDrop = _G.onObjectDrop, onObjectPickUp = _G.onObjectPickUp }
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
end)

after_each(function()
    _G.onObjectDrop = saved_globals.onObjectDrop -- luacheck: ignore 122
    _G.onObjectPickUp = saved_globals.onObjectPickUp -- luacheck: ignore 122
    State.bot_players = {}
    State.pending_decision = nil
    _tts_mock.restore()
end)

-- =========================================================================
describe("S85 BOT3-n -- Bot.terrain_points", function()
    it("every point is engine-legal at the point AND at its four jitters", function()
        terrain_turn()
        -- An opponent piece is down, so every validator term is in force (the
        -- points kept here happen to sit well clear of it; the two examples
        -- below are the ones where the jitter decides).
        State.terrain_pieces = {
            {
                guid = "RED",
                card_name = "Red piece",
                footprint = Geometry.obb_footprint({ x = -4, y = 1, z = 0 }, { x = 6, y = 1, z = 4 }, 0),
            },
        }
        local pts = Bot.terrain_points("BIG", 6)
        assert.are.equal(6, #pts)
        local base = Geometry.obb_footprint({ x = BIG_TRAY[1], y = 1, z = BIG_TRAY[3] }, { x = 6, y = 1, z = 4 }, 0)
        for _, p in ipairs(pts) do
            assert.are.equal(0, p.x % Bot.TERRAIN_STEP, "on the lattice")
            assert.are.equal(0, p.z % Bot.TERRAIN_STEP, "on the lattice")
            assert.is_true(p.yaw == 0 or p.yaw == 90)
            for _, j in ipairs(jitters(p.x, p.z)) do
                local ok, why = Placement.validate_terrain_placement(Geometry.transform_footprint(base, j, p.yaw))
                assert.is_true(ok, tostring(why) .. " at " .. j[1] .. "," .. j[2])
            end
        end
    end)

    -- T1 (r2): the jitter must DECIDE. Real geometry: a 29.6" piece fits the
    -- 30" board only with zero margin, so every centre is legal and every
    -- +/-0.3" jitter is off the board. Without the jitter it would be offered
    -- (the centre first).
    it("a piece that fits only with no margin is not offered at all", function()
        terrain_turn({ big_size = { 29.6, 4 } })
        local base = Geometry.obb_footprint({ x = BIG_TRAY[1], y = 1, z = BIG_TRAY[3] }, { x = 29.6, y = 1, z = 4 }, 0)
        assert.is_true(Placement.validate_terrain_placement(Geometry.transform_footprint(base, { 0, 0 }, 0)))
        assert.is_false(Placement.validate_terrain_placement(Geometry.transform_footprint(base, { 0.3, 0 }, 0)))
        assert.are.same({}, Bot.terrain_points("BIG", 3))
    end)

    -- T1 (r2): the head of the sort, refused ONLY one jitter away, is skipped
    -- and the next candidate leads.
    it("the best point, legal at its centre but not at one jitter, is skipped", function()
        terrain_turn()
        local best = Bot.terrain_points("BIG", 1)[1]
        local real = Placement.validate_terrain_placement
        Placement.validate_terrain_placement = function(fp)
            if
                math.abs(fp.origin[1] - (best.x + Bot.PLACE_JITTER)) < 1e-6
                and math.abs(fp.origin[2] - best.z) < 1e-6
            then
                return false, "stub: one jitter east of the best point"
            end
            return real(fp)
        end
        local pts = Bot.terrain_points("BIG", 3)
        Placement.validate_terrain_placement = real
        assert.is_true(#pts > 0)
        for _, p in ipairs(pts) do
            assert.is_false(p.x == best.x and p.z == best.z, "the jitter-refused point must not come back")
        end
    end)

    it("policy: an empty board puts the first piece in the centre", function()
        terrain_turn()
        local pts = Bot.terrain_points("BIG", 3)
        assert.are.same({ 0, 0, 0 }, { pts[1].x, pts[1].z, pts[1].yaw })
    end)

    it("policy: spread -- away from placed terrain, best score first", function()
        terrain_turn()
        State.terrain_pieces = {
            {
                guid = "RED",
                footprint = Geometry.obb_footprint({ x = -8, y = 1, z = 0 }, { x = 6, y = 1, z = 4 }, 0),
            },
        }
        local pts = Bot.terrain_points("BIG", 5)
        assert.is_true(pts[1].x > 0, "the first point is on the far side: " .. pts[1].x)
        for i = 2, #pts do
            assert.is_true(pts[i - 1].score >= pts[i].score, "scores are non-increasing")
        end
    end)

    it("a piece that fits nowhere gives no point", function()
        terrain_turn({ big_size = { 40, 40 } })
        assert.are.same({}, Bot.terrain_points("BIG", 3))
    end)

    it("both yaws are offered: the rotated piece follows at the same point", function()
        terrain_turn()
        local pts = Bot.terrain_points("BIG", 2)
        assert.are.same({ 0, 0, 90 }, { pts[2].x, pts[2].z, pts[2].yaw })
    end)

    it("the gap cap: past TERRAIN_GAP_CAP of room, the centre pull wins", function()
        terrain_turn()
        -- A small piece far off: every point has more than the cap of room,
        -- so the centre leads. Uncapped, the bot would flee to the far edge.
        State.terrain_pieces = {
            { guid = "RED", footprint = Geometry.obb_footprint({ x = -12, y = 1, z = 0 }, { x = 2, y = 1, z = 2 }, 0) },
        }
        local pts = Bot.terrain_points("BIG", 1)
        assert.are.same({ 0, 0 }, { pts[1].x, pts[1].z })
    end)

    -- F3: a budget on the validator calls of one search.
    -- Fix round 2 (LIVE regression of round 1): Red's first piece at the
    -- centre, then Blue's search ran its 150-call budget out on the illegal
    -- head of the sort (edges, corners) and SKIPPED -- permanently. Measured in
    -- busted on round-1 code: a 6" piece after a 6" centre piece needs ~350
    -- validator calls before its first legal point. The shape, at real-ish
    -- Starcast Halls sizes (scale 1.6-2.3 -> about 5-7.6").
    local function centre_piece(size)
        State.terrain_pieces = {
            {
                guid = "RED",
                footprint = Geometry.obb_footprint({ x = 0, y = 1, z = 0 }, { x = size, y = 1, z = size }, 0),
            },
        }
    end

    it("LIVE SHAPE: after a centre piece the second search still finds a legal point", function()
        terrain_turn({ big_size = { 6, 6 } })
        centre_piece(6)
        local pts = Bot.terrain_points("BIG", 3)
        assert.is_true(#pts > 0, "a legal point exists and must be found")
        -- Round 1 spent ~350 calls before this point; the exact bounds
        -- prefilter drops the off-board head of the sort for free.
        assert.is_true(Bot._last_terrain_search.prefiltered > 0)
        assert.is_true(Bot._last_terrain_search.calls <= Bot.TERRAIN_VALIDATION_BUDGET)
    end)

    it("LIVE SHAPE through the driver: the bot carries, it does not skip", function()
        terrain_turn({ big_size = { 6, 6 } })
        centre_piece(6)
        -- A small slice, so this shape needs several: the search must RESUME,
        -- never fall to skip because a slice ran out (round 1's live failure).
        Bot.TERRAIN_VALIDATION_BUDGET = 20
        local words = {}
        for _ = 1, 40 do
            local w = Bot.tick()
            table.insert(words, w)
            if Bot._last_carry then
                break
            end
        end
        assert.is_false(State.placement.skip_request.p2, "skipped: " .. table.concat(words, ","))
        assert.are.equal("accepted", Bot._last_carry.outcome)
        assert.are.equal("searching", words[1], "the first slice did not finish the search")
    end)

    it("the bounds prefilter keeps a point legal at every jitter, on all four edges", function()
        -- A 9" piece 10" off centre: 10 + 4.5 + 0.3 = 14.8 <= 15, legal at every
        -- jitter, so it must stay a candidate (twice the jitter, 15.1, would
        -- drop it). One point per edge: each prefilter term is pinned.
        terrain_turn({ big_size = { 9, 9 } })
        local base = Geometry.obb_footprint({ x = BIG_TRAY[1], y = 1, z = BIG_TRAY[3] }, { x = 9, y = 1, z = 9 }, 0)
        local st = Bot.terrain_search_new("BIG", 3)
        for _, at in ipairs({ { 10, 0 }, { -10, 0 }, { 0, 10 }, { 0, -10 } }) do
            for _, j in ipairs(jitters(at[1], at[2])) do
                assert.is_true(Placement.validate_terrain_placement(Geometry.transform_footprint(base, j, 0)))
            end
            local kept = false
            for _, c in ipairs(st.cands) do
                if c.x == at[1] and c.z == at[2] and c.yaw == 0 then
                    kept = true
                end
            end
            assert.is_true(kept, "dropped " .. at[1] .. "," .. at[2])
        end
    end)

    it("a slice never starts a candidate it cannot finish", function()
        terrain_turn()
        local st = Bot.terrain_search_new("BIG", 3)
        -- The head (0,0) and (0,0,90) are both legal: 5 checks each. A slice of
        -- 7 takes the first whole and stops; it never begins the second.
        Bot.terrain_search_step(st, 7)
        assert.are.equal(5, st.calls)
        assert.are.equal(1, #st.out)
        assert.is_false(st.done)
        Bot.terrain_search_step(st, 7)
        assert.are.equal(10, st.calls)
        assert.are.equal(2, #st.out)
    end)

    it("a finished search is not reused once more terrain is down", function()
        terrain_turn()
        local item = Bot.next_item()
        assert.is_true(search_to_end(item), "the search ends")
        local first = Bot._terrain_search
        assert.is_not_nil(Bot._terrain_search_result("BIG"))
        centre_piece(2) -- the board changed under the finished search
        assert.is_nil(Bot._terrain_search_result("BIG"))
        Bot._terrain_search_pending(item)
        assert.are_not.equal(first, Bot._terrain_search)
    end)

    it("each tick spends at most one slice of TERRAIN_VALIDATION_BUDGET validator calls", function()
        terrain_turn({ big_size = { 6, 6 } })
        centre_piece(6)
        Bot.TERRAIN_VALIDATION_BUDGET = 20
        local calls = 0
        local real = Placement.validate_terrain_placement
        Placement.validate_terrain_placement = function(fp)
            calls = calls + 1
            return real(fp)
        end
        local per_tick = {}
        for _ = 1, 10 do
            calls = 0
            local w = Bot.tick()
            table.insert(per_tick, calls)
            if w ~= "searching" then
                break
            end
        end
        Placement.validate_terrain_placement = real
        for i, n in ipairs(per_tick) do
            assert.is_true(n <= Bot.TERRAIN_VALIDATION_BUDGET, "tick " .. i .. " spent " .. n)
        end
        assert.is_true(#per_tick >= 2)
    end)

    it("the slice budget's VALUE: a 242-check exhaustive search takes exactly two slices", function()
        terrain_turn({ big_size = { 7.6, 7.6 } })
        centre_piece(7.6)
        -- S89 fixture amendment: this example pins the slice budget against
        -- the COARSE lattice's 242 checks; the S89 fine pass (appended after
        -- them) is switched off here; its own worst case (calls / slices) is
        -- pinned in spec/s89_bot_hard_policy_spec.lua ("terrain worst case").
        local fine = Bot.TERRAIN_FINE_STEP
        Bot.TERRAIN_FINE_STEP = nil
        finally(function()
            Bot.TERRAIN_FINE_STEP = fine
        end)
        local words = {}
        for _ = 1, 10 do
            local w = Bot.tick()
            table.insert(words, w)
            if w ~= "searching" then
                break
            end
        end
        local st = Bot._terrain_search
        assert.are.equal(242, st.calls, "the fixture's candidate checks")
        assert.are.equal(2, st.slices, "150 per slice: " .. table.concat(words, ","))
        -- S90: the probe tick, the coarse tick (the fine pass is off here), then
        -- the two slices: the second finishes the search and acts.
        assert.are.same({ "searching", "searching", "searching", "acted" }, words)
    end)

    it("skip comes only when the candidate set is exhausted", function()
        -- 7.6" after a 7.6" centre piece: nothing fits anywhere.
        terrain_turn({ big_size = { 7.6, 7.6 } })
        centre_piece(7.6)
        local words = {}
        for _ = 1, 60 do
            local w = Bot.tick()
            table.insert(words, w)
            if State.placement.skip_request.p2 then
                break
            end
        end
        assert.is_true(State.placement.skip_request.p2)
        local st = Bot._terrain_search
        assert.is_true(st.done)
        assert.is_true(st.cursor > #st.cands, "every candidate was checked before the skip")
        assert.are.same({}, st.out)
        assert.are.equal("searching", words[1])
    end)

    it("the bounds prefilter is sound: every candidate it drops, the engine refuses", function()
        terrain_turn({ big_size = { 6, 6 } })
        centre_piece(6)
        local st = Bot.terrain_search_new("BIG", 3)
        assert.is_true(#st.prefiltered > 0)
        local base = Geometry.obb_footprint({ x = BIG_TRAY[1], y = 1, z = BIG_TRAY[3] }, { x = 6, y = 1, z = 6 }, 0)
        for _, c in ipairs(st.prefiltered) do
            local all_ok = true
            for _, j in ipairs(jitters(c.x, c.z)) do
                if not Placement.validate_terrain_placement(Geometry.transform_footprint(base, j, c.yaw)) then
                    all_ok = false
                end
            end
            assert.is_false(all_ok, "prefilter dropped an engine-legal point " .. c.x .. "," .. c.z)
        end
        -- And it is not vacuous: a candidate whose footprint touches the
        -- board edge exactly at a jitter is dropped.
        local edge = false
        for _, c in ipairs(st.prefiltered) do
            if c.x == 12 and c.z == 0 then
                edge = true
            end
        end
        assert.is_true(edge, "x=12: 6-inch piece reaches 15.3 at +0.3")
    end)

    -- T2: the probe path (the live main path) runs and is the footprint used.
    it("the raycast probe is the footprint judged, not the OBB bounds", function()
        terrain_turn()
        -- The bounds say 6x4, but the raycasts hit only a 2x2 core: the
        -- probe's footprint is the small one.
        local saved_cast = Physics.cast
        Physics.cast = function(o)
            local hits = {}
            for g, obj in pairs(objs) do
                if
                    not obj.destroyed
                    and math.abs(o.origin[1] - obj.pos.x) <= 1
                    and math.abs(o.origin[3] - obj.pos.z) <= 1
                then
                    table.insert(hits, { hit_object = obj, guid = g })
                end
            end
            return hits
        end
        local probes, res = 0, nil
        -- S92: probe_footprint caches per piece; start this search cold so
        -- the raycast path below is the one exercised.
        Geometry.clear_footprint_cache()
        local real_probe = Geometry.probe_footprint
        Geometry.probe_footprint = function(g, o)
            probes = probes + 1
            res = o and o.resolution
            return real_probe(g, o)
        end
        local widths = {}
        local real_tf = Geometry.transform_footprint
        Geometry.transform_footprint = function(f, ...)
            widths[f.bounds.max_x - f.bounds.min_x] = true
            return real_tf(f, ...)
        end
        local pts = Bot.terrain_points("BIG", 3)
        Geometry.transform_footprint = real_tf
        Geometry.probe_footprint = real_probe
        Physics.cast = saved_cast
        assert.are.equal(1, probes, "probed ONCE per search")
        assert.are.equal(0.25, res, "at the engine's resolution")
        assert.is_true(#pts > 0)
        local n = 0
        for w, _ in pairs(widths) do
            n = n + 1
            assert.is_true(w <= 2.5, "every candidate is the probed 2x2 core, not the 6-inch OBB: " .. w)
        end
        assert.are.equal(1, n)
    end)
end)

-- =========================================================================
describe("S85 BOT3-o -- which piece", function()
    it("the piece check_size_order accepts: largest first, then the next", function()
        terrain_turn()
        assert.is_true((Placement.check_size_order("BIG")))
        assert.is_false((Placement.check_size_order("SMALL")))
        assert.are.equal("BIG", (Bot.terrain_piece("player2")))
        table.insert(State.terrain_pieces, { guid = "BIG" })
        assert.are.equal("SMALL", (Bot.terrain_piece("player2")))
    end)

    -- Per term (the sort and the check each shadow the other's mutation):
    it("the engine's size-order verdict wins over the bot's own ordering", function()
        terrain_turn()
        local real = Placement.check_size_order
        Placement.check_size_order = function(g)
            return g == "SMALL"
        end
        local got = Bot.terrain_piece("player2")
        Placement.check_size_order = real
        assert.are.equal("SMALL", got)
    end)

    it("when the engine accepts several (the tie band, fail-open), the largest goes first", function()
        terrain_turn()
        local real = Placement.check_size_order
        Placement.check_size_order = function()
            return true
        end
        local got = Bot.terrain_piece("player2")
        Placement.check_size_order = real
        assert.are.equal("BIG", got)
    end)

    it("a destroyed tray piece is passed over for the next live one", function()
        terrain_turn()
        local real = Placement.check_size_order
        Placement.check_size_order = function()
            return true
        end
        objs.BIG.destroyed = true
        local got = Bot.terrain_piece("player2")
        Placement.check_size_order = real
        assert.are.equal("SMALL", got)
    end)

    it("no piece once PIECES_PER_PLAYER of its own are down", function()
        terrain_turn()
        local saved = Placement.PIECES_PER_PLAYER
        Placement.PIECES_PER_PLAYER = 1
        table.insert(State.terrain_pieces, { guid = "BIG" })
        local got = Bot.terrain_piece("player2")
        Placement.PIECES_PER_PLAYER = saved
        assert.is_nil(got)
    end)

    -- S239: skip stays last -- under the agreement rule it is a proposal the
    -- human can cancel by placing (spec/s239_terrain_skip_agreement_spec.lua).
    it("the answers carry the size-order piece, and skip is last", function()
        terrain_turn()
        local answers = Bot.answers(Bot.next_item())
        assert.is_true(#answers >= 2)
        assert.are.equal("skip terrain", answers[#answers].label)
        for i = 1, #answers - 1 do
            assert.are.equal("BIG", answers[i].guid)
        end
    end)
end)

-- =========================================================================
describe("S85 BOT3-r -- the carry", function()
    it("mid-carry the keep-out rings are up; they stay up until the confirm", function()
        terrain_turn()
        _tts_mock.wait_time_defer(true)
        assert.is_false(Placement._keepout_visible)
        assert.are.equal("acted", act_tick())
        assert.is_true(Placement._keepout_visible, "onObjectPickUp painted the rings")
        assert.are.equal("BIG", Bot._carrying.guid)
        -- S98: the flight is tick-driven on a LOCKED piece; it is unlocked
        -- only once it is down, before the drop (s98_bot_fluid_spec).
        assert.is_true(objs.BIG.locked, "locked for the flight")
        assert.are.equal("carrying", Bot.tick())
        assert.are.equal("carrying", Bot.tick())
        assert.is_nil(State.placement.pending_drop)
        -- the flight ends: the exact set; then the settle watch.
        while _tts_mock.wait_time_pending() > 0 do
            _tts_mock.wait_time_step()
        end
        assert.is_not_nil(State.placement.pending_drop)
        assert.are.equal("BIG", State.placement.pending_drop.guid)
        assert.is_nil(Bot._carrying, "the latch clears on success")
        assert.are.equal("accepted", Bot._last_carry.outcome)
        assert.is_true(objs.BIG.locked, "F1: locked the moment the engine accepts the drop")
        assert.is_true(Placement._keepout_visible, "rings stay up from pickup to confirm")
        -- One pace, then the confirm.
        assert.are.equal("cooldown", Bot.tick())
        assert.is_not_nil(State.placement.pending_drop)
        assert.is_true(tick_until(function()
            return State.placement.pending_drop == nil
        end, 6))
        assert.is_false(Placement._keepout_visible)
        assert.are.equal("BIG", State.terrain_pieces[1].guid)
        local t = Bot._last_carry.target
        assert.are.same({ t[1], t[3] }, { objs.BIG.pos.x, objs.BIG.pos.z })
    end)

    it("the drop goes through onObjectDrop: no other door sets pending_drop", function()
        terrain_turn()
        local drops = 0
        _G.onObjectDrop = function() -- luacheck: ignore 122
            drops = drops + 1
        end
        local direct = 0
        local real = Placement.on_drop_terrain
        Placement.on_drop_terrain = function(...)
            direct = direct + 1
            return real(...)
        end
        act_tick()
        Placement.on_drop_terrain = real
        assert.are.equal(1, drops)
        assert.are.equal(0, direct)
        assert.is_nil(State.placement.pending_drop)
        assert.is_nil(Bot._carrying)
    end)

    it("the husk drop goes through onObjectDrop too (the teleport path is gone)", function()
        husk_turn()
        _G.onObjectDrop = function() end -- luacheck: ignore 122
        local direct = 0
        local real = Placement.on_drop_husk
        Placement.on_drop_husk = function(...)
            direct = direct + 1
            return real(...)
        end
        Bot.tick()
        Placement.on_drop_husk = real
        assert.are.equal(0, direct)
        assert.is_nil(State.placement.pending_drop)
    end)

    it("an ENGINE refusal sends the piece home and the NEXT candidate is carried", function()
        terrain_turn()
        _tts_mock.wait_time_defer(true)
        assert.are.equal("acted", act_tick())
        local first = Bot._carrying.target
        -- The engine refuses exactly the first target (and its nudge).
        local real = Placement.validate_terrain_placement
        Placement.validate_terrain_placement = function(fp)
            if math.abs(fp.origin[1] - first[1]) < 0.6 and math.abs(fp.origin[2] - first[3]) < 0.6 then
                return false, "stub refusal"
            end
            return real(fp)
        end
        while _tts_mock.wait_time_pending() > 0 do
            _tts_mock.wait_time_step()
        end
        Placement.validate_terrain_placement = real
        _tts_mock.wait_time_defer(false)
        assert.are.equal("refused", Bot._last_carry.outcome)
        assert.is_nil(Bot._carrying, "the latch clears on refusal")
        assert.is_nil(State.placement.pending_drop)
        assert.are.same(BIG_TRAY, { objs.BIG.pos.x, objs.BIG.pos.y, objs.BIG.pos.z }, "sent home")
        assert.is_true(objs.BIG.locked, "F4: re-locked at home")
        local answers = Bot._watch.answers
        local refused = Bot._last_carry
        assert.is_true(tick_until(function()
            return Bot._last_carry ~= refused
        end, 20))
        assert.are.equal("accepted", Bot._last_carry.outcome)
        local p2 = answers[2].point
        assert.are.same({ p2.x, p2.z }, { Bot._last_carry.target[1], Bot._last_carry.target[3] })
    end)

    it("F2: settle drift past the jitter abandons the carry: home, locked, no drop", function()
        terrain_turn()
        local drops = 0
        local real_drop = _G.onObjectDrop
        _G.onObjectDrop = function(...) -- luacheck: ignore 122
            drops = drops + 1
            return real_drop(...)
        end
        -- S98: the flight writes many positions; the one that drifts is the
        -- set that puts the piece down ON the target (the old exact set).
        objs.BIG.drift = landing_drift()
        assert.are.equal("acted", act_tick())
        assert.are.equal("drift", Bot._last_carry.outcome)
        assert.are.equal(0, drops, "a drifted piece is never dropped")
        assert.is_nil(Bot._carrying)
        assert.is_nil(State.placement.pending_drop)
        assert.are.same(BIG_TRAY, { objs.BIG.pos.x, objs.BIG.pos.y, objs.BIG.pos.z })
        assert.is_true(objs.BIG.locked)
        assert.is_false(Placement._keepout_visible, "the bot's rings come down with the abandoned carry")
    end)

    -- S98: there is no smooth lift any more; the flight itself waits for a
    -- piece still smooth-moving at pickup.
    it("F2: the flight waits for a smooth move to end; the drop waits for any smooth move", function()
        terrain_turn()
        _tts_mock.wait_time_defer(true)
        objs.BIG.moving = true
        act_tick()
        while _tts_mock.wait_time_pending() > 0 do
            _tts_mock.wait_time_step()
        end
        local function n_set()
            local n = 0
            for _, c in ipairs(objs.BIG.calls) do
                if c == "setPosition" then
                    n = n + 1
                end
            end
            return n
        end
        assert.are.equal(0, n_set(), "no write while the piece is still moving")
        objs.BIG.moving = false
        _tts_mock.wait_settle()
        assert.are.equal(1, n_set())
        -- Now something smooth-moves the piece again (a nudge, a snap): the
        -- drop waits even though it reads resting.
        objs.BIG.moving = true
        while _tts_mock.wait_time_pending() > 0 do
            _tts_mock.wait_time_step()
        end
        _tts_mock.wait_settle()
        assert.is_nil(State.placement.pending_drop)
        assert.is_not_nil(Bot._carrying)
        objs.BIG.moving = false
        _tts_mock.wait_settle()
        assert.is_not_nil(State.placement.pending_drop)
        assert.is_nil(Bot._carrying)
    end)

    it("F2: a piece that never stops moving times out into the flight", function()
        terrain_turn()
        objs.BIG.moving = true
        act_tick()
        _tts_mock.wait_timeout()
        local seen = false
        for _, c in ipairs(objs.BIG.calls) do
            if c == "setPosition" then
                seen = true
            end
        end
        assert.is_true(seen)
    end)

    it("F4: a drop _handle_drop does not take sends the piece home", function()
        terrain_turn()
        -- _handle_drop returning false (no footprint, out of its envelope):
        -- nothing in the engine moves the piece, so the bot must.
        local real = Placement._handle_drop
        Placement._handle_drop = function()
            return false
        end
        act_tick()
        Placement._handle_drop = real
        assert.are.equal("refused", Bot._last_carry.outcome)
        assert.is_nil(State.placement.pending_drop)
        assert.are.same(BIG_TRAY, { objs.BIG.pos.x, objs.BIG.pos.y, objs.BIG.pos.z })
        assert.is_true(objs.BIG.locked)
    end)

    -- S239: the skip after every refused carry is a PROPOSAL now (rules §3.2:
    -- terrain ends early only by agreement); the sequence that follows it is in
    -- spec/s239_terrain_skip_agreement_spec.lua.
    it("F9: every candidate is tried before the bot skips", function()
        terrain_turn()
        local answers = Bot.answers(Bot.next_item())
        local n_carry = #answers - 1
        assert.is_true(n_carry >= 2)
        local real = Placement.validate_terrain_placement
        local carries = 0
        local real_carry = Bot.carry
        Bot.carry = function(...)
            carries = carries + 1
            -- Everything is refused at the drop (after the answers are built).
            Placement.validate_terrain_placement = function()
                return false, "stub"
            end
            return real_carry(...)
        end
        tick_until(function()
            return State.placement.skip_request.p2
        end, 80)
        Bot.carry = real_carry
        Placement.validate_terrain_placement = real
        assert.is_true(State.placement.skip_request.p2)
        assert.are.equal(n_carry, carries)
    end)

    it("F9: the drop height is the tray height + 0.1, floored at the mat", function()
        terrain_turn()
        Bot.carry("player2", "BIG", { 0, 0 }, 0)
        assert.are.equal(BIG_TRAY[2] + 0.1, Bot._last_carry.target[2])
        terrain_turn()
        objs.BIG.pos.y = 0.2
        Bot.carry("player2", "BIG", { 0, 0 }, 0)
        assert.are.equal(Bot.CARRY_MIN_Y + 0.1, Bot._last_carry.target[2])
    end)

    it("skips when no candidate exists", function()
        terrain_turn({ big_size = { 40, 40 } })
        local answers = Bot.answers(Bot.next_item())
        assert.are.equal(1, #answers)
        assert.are.equal("acted", act_tick())
        assert.is_true(State.placement.skip_request.p2)
    end)

    it("timeout: a piece that never rests is dropped anyway, and the latch clears", function()
        terrain_turn()
        objs.BIG.resting = false
        act_tick()
        assert.is_not_nil(Bot._carrying)
        assert.are.equal(1, _tts_mock.wait_pending())
        _tts_mock.wait_timeout()
        assert.is_nil(Bot._carrying)
        assert.is_true(Bot._last_carry.timed_out)
        assert.are.equal("accepted", Bot._last_carry.outcome)
        assert.is_not_nil(State.placement.pending_drop)
    end)

    it("destroyed mid-carry: no drop, the latch clears", function()
        terrain_turn()
        _tts_mock.wait_time_defer(true)
        act_tick()
        objs.BIG.destroyed = true
        local before = #objs.BIG.calls
        while _tts_mock.wait_time_pending() > 0 do
            _tts_mock.wait_time_step()
        end
        assert.is_nil(Bot._carrying)
        assert.are.equal("destroyed", Bot._last_carry.outcome)
        assert.is_nil(State.placement.pending_drop)
        -- A destroyed handle is never touched again (a CLR NRE on stale
        -- userdata bypasses pcall in TTS): the GUID is re-resolved each step.
        assert.are.equal(before, #objs.BIG.calls)
    end)

    it("T3: onObjectDrop throws: outcome failed, one red line, the latch clears, the piece goes home", function()
        terrain_turn()
        _G.onObjectDrop = function() -- luacheck: ignore 122
            error("boom")
        end
        act_tick()
        assert.are.equal("failed", Bot._last_carry.outcome)
        assert.is_nil(Bot._carrying)
        assert.are.equal(1, #lines_with("could not put its piece down"))
        assert.are.same(BIG_TRAY, { objs.BIG.pos.x, objs.BIG.pos.y, objs.BIG.pos.z })
    end)

    it("T3: destroyed during the settle watch: outcome destroyed, the latch clears", function()
        terrain_turn()
        objs.BIG.resting = false
        act_tick()
        assert.is_not_nil(Bot._carrying)
        objs.BIG.destroyed = true
        _tts_mock.wait_settle()
        assert.is_nil(Bot._carrying)
        assert.are.equal("destroyed", Bot._last_carry.outcome)
        assert.is_nil(State.placement.pending_drop)
    end)

    it("T3: destroyed between the settle and the drop: outcome destroyed", function()
        terrain_turn()
        objs.BIG.resting = false
        act_tick()
        -- The settle predicate fires (resting), and the piece dies in the
        -- same frame before the drop resolves it.
        objs.BIG.resting = true
        local real_live = getObjectFromGUID
        local calls = 0
        _G.getObjectFromGUID = function(g) -- luacheck: ignore 122
            calls = calls + 1
            if calls > 1 then
                objs.BIG.destroyed = true
            end
            return real_live(g)
        end
        _tts_mock.wait_settle()
        _G.getObjectFromGUID = real_live -- luacheck: ignore 122
        assert.is_nil(Bot._carrying)
        assert.are.equal("destroyed", Bot._last_carry.outcome)
        assert.is_nil(State.placement.pending_drop)
    end)

    it("F7: the seat stops being a bot mid-carry: the carry aborts and the piece goes home", function()
        terrain_turn()
        _tts_mock.wait_time_defer(true)
        act_tick()
        State.bot_players = {}
        while _tts_mock.wait_time_pending() > 0 do
            _tts_mock.wait_time_step()
        end
        assert.is_nil(Bot._carrying)
        assert.are.equal("aborted", Bot._last_carry.outcome)
        assert.is_nil(State.placement.pending_drop)
        assert.are.same(BIG_TRAY, { objs.BIG.pos.x, objs.BIG.pos.y, objs.BIG.pos.z })
    end)

    it("F7: Bot.stop mid-carry aborts the carry too", function()
        terrain_turn()
        _tts_mock.wait_time_defer(true)
        act_tick()
        Bot.stop()
        while _tts_mock.wait_time_pending() > 0 do
            _tts_mock.wait_time_step()
        end
        assert.is_nil(Bot._carrying)
        assert.are.equal("aborted", Bot._last_carry.outcome)
        assert.is_nil(State.placement.pending_drop)
    end)

    it("B16 (BOT3-v): a husk sent home is left UNLOCKED (the shared pool)", function()
        husk_turn()
        local real = Placement.validate_husk_placement
        Placement.validate_husk_placement = function(pos)
            if pos[1] < -15 then
                return real(pos)
            end
            return false, "stub refusal" -- the drop is refused
        end
        local real_proj = Placement.project_husk_to_legal
        Placement.project_husk_to_legal = function()
            return nil
        end
        Bot.carry("player2", "HA", { 9, 9 }, 0)
        Placement.validate_husk_placement = real
        Placement.project_husk_to_legal = real_proj
        assert.are.equal("refused", Bot._last_carry.outcome)
        assert.are.same({ -20, 1, 0 }, { objs.HA.pos.x, objs.HA.pos.y, objs.HA.pos.z })
        assert.is_false(objs.HA.locked, "a locked husk tray would freeze the human's husk turn")
    end)

    it("B19: CARRY_TICK_CAP outlasts the slowest healthy carry", function()
        -- S98: the pre-flight smooth-move wait + the tick-driven flight.
        local worst = Bot.CARRY_FLIGHT_TIMEOUT
            + Bot.CARRY_LIFT_S
            + Bot.CARRY_TRAVEL_S
            + Bot.CARRY_LOWER_S
            + Bot.CARRY_MIN_SETTLE
            + Bot.CARRY_SETTLE_TIMEOUT
        assert.is_true(Bot.CARRY_TICK_CAP * Bot.TICK_SECONDS > worst)
        -- Behaviourally: a carry still in flight after 11 ticks (5.5 s) is
        -- waited for, then lands.
        terrain_turn()
        _tts_mock.wait_time_defer(true)
        act_tick()
        for _ = 1, 11 do
            assert.are.equal("carrying", Bot.tick())
        end
        while _tts_mock.wait_time_pending() > 0 do
            _tts_mock.wait_time_step()
        end
        assert.are.equal("accepted", Bot._last_carry.outcome)
    end)

    it("B7: onObjectDrop throws AFTER the engine accepted: failed, but the piece stays for its confirm", function()
        terrain_turn()
        local real_drop = _G.onObjectDrop
        _G.onObjectDrop = function(...) -- luacheck: ignore 122
            real_drop(...)
            error("late boom")
        end
        act_tick()
        assert.are.equal("failed", Bot._last_carry.outcome)
        assert.are.equal("BIG", State.placement.pending_drop.guid)
        local t = Bot._last_carry.target
        assert.are.same({ t[1], t[3] }, { objs.BIG.pos.x, objs.BIG.pos.z }, "not sent home")
    end)

    it("B17/B20: send-home restores the tray yaw; the rings stay only while a drop is pending", function()
        terrain_turn()
        objs.BIG.rot.y = 30
        objs.BIG.drift = landing_drift()
        Bot.carry("player2", "BIG", { 0, 0 }, 90)
        assert.are.equal("drift", Bot._last_carry.outcome)
        assert.are.equal(30, objs.BIG.rot.y, "B20: the tray yaw is restored")
        -- With a pending drop up (another piece's), send-home keeps the rings.
        State.placement.pending_drop = { guid = "SMALL", position = { 0, 1, 0 }, kind = "terrain" }
        Placement._show_keepout_lines()
        Bot._send_home("BIG")
        assert.is_true(Placement._keepout_visible, "B17")
        State.placement.pending_drop = nil
        Bot._send_home("BIG")
        assert.is_false(Placement._keepout_visible)
    end)

    it("G12: the bot's pending piece re-dropped by the human gets its pending YAW back", function()
        terrain_turn()
        Bot.carry("player2", "BIG", { 0, 0 }, 90)
        assert.are.equal(90, State.placement.pending_drop.rotation_y)
        objs.BIG.rot.y = 0
        objs.BIG.pos = { x = 3, y = 1.1, z = 3 }
        onObjectDrop("Red", objs.BIG)
        assert.are.equal(90, objs.BIG.rot.y)
    end)

    it("the exact set carries the yaw, and the drop's footprint has it", function()
        terrain_turn()
        assert.is_true(Bot.carry("player2", "BIG", { 0, 0 }, 90))
        assert.are.equal(90, objs.BIG.rot.y)
        assert.are.equal("accepted", Bot._last_carry.outcome)
        assert.are.equal(90, State.placement.pending_drop.rotation_y)
    end)

    it("a leaked latch is dropped after CARRY_TICK_CAP ticks", function()
        terrain_turn()
        Bot._carrying = { guid = "BIG", pk = "player2", token = {}, ticks = 0, colour = "Blue" }
        objs.BIG.pos = { x = 0, y = 1.2, z = 0 } -- left mid-board by the lost carry
        objs.BIG.locked = false
        -- A cooldown keeps the abandoning tick from starting the next carry
        -- in the same tick, so what the abandon itself did can be read.
        Bot._cooldown = 5
        for _ = 1, Bot.CARRY_TICK_CAP do
            assert.are.equal("carrying", Bot.tick())
        end
        assert.are_not.equal("carrying", Bot.tick())
        assert.is_nil(Bot._carrying)
        assert.are.equal("abandoned", Bot._last_carry.outcome)
        assert.are.same(BIG_TRAY, { objs.BIG.pos.x, objs.BIG.pos.y, objs.BIG.pos.z }, "F4: home, not left on the mat")
        assert.is_true(objs.BIG.locked)
    end)
end)

-- =========================================================================
describe("S85 BOT3-q -- husks and the corner", function()
    it("the husk is carried to a legal point nearest the planned corner", function()
        husk_turn()
        _tts_mock.wait_time_defer(true)
        assert.are.equal("acted", Bot.tick())
        assert.is_true(Placement._keepout_visible, "the husk-stage rings are up mid-carry")
        assert.are.equal("HA", Bot._carrying.guid)
        while _tts_mock.wait_time_pending() > 0 do
            _tts_mock.wait_time_step()
        end
        local pd = State.placement.pending_drop
        assert.are.equal("husk", pd.kind)
        local corner = Bot.planned_corner("player2")
        assert.is_true(Config.DEPLOYMENT_CORNERS[corner][3] > 0, "Blue plans a corner on its own side")
        local at = { pd.position[1], pd.position[3] }
        local mine = dist2(at, corner_xz(corner))
        for i = 1, 4 do
            if i ~= corner then
                assert.is_true(mine < dist2(at, corner_xz(i)))
            end
        end
        for _, j in ipairs(jitters(at[1], at[2])) do
            assert.is_true(Placement.validate_husk_placement({ j[1], 1, j[2] }))
        end
        assert.is_true(tick_until(function()
            return State.placement.pending_drop == nil
        end, 6))
        assert.are.equal(1, State.placement.turn)
    end)

    it("F5: no husk point within a jitter of an unknown (region-less) piece", function()
        State.husks = {}
        local p0 = Bot.husk_points(1, corner_xz(1))[1]
        -- A region-less piece whose edge sits 0.55" from p0's centre: clear of
        -- the 0.4" base, inside base + jitter.
        local fp = Geometry.obb_footprint({ x = p0[1] - 0.55 - 1, y = 1, z = p0[3] }, { x = 2, y = 1, z = 2 }, 0)
        State.terrain_pieces = { { guid = "U", footprint = fp, regions = {} } }
        assert.is_false(Geometry.circle_overlaps_footprint({ p0[1], p0[3] }, Placement.HUSK_BASE_RADIUS, fp))
        for _, p in ipairs(Bot.husk_points(3, corner_xz(1))) do
            assert.is_false(
                Geometry.circle_overlaps_footprint({ p[1], p[3] }, Placement.HUSK_BASE_RADIUS + Bot.PLACE_JITTER, fp)
            )
        end
    end)

    it("the planned corner is re-keyed per placement", function()
        husk_turn()
        assert.are.equal(1, Bot.planned_corner("player2"))
        Bot._placement_plan.corners.player2 = 2 -- a stale plan of this placement
        assert.are.equal(2, Bot.planned_corner("player2"))
        Placement.reset() -- a new placement table
        assert.are.equal(1, Bot.planned_corner("player2"))
    end)

    it("husk points come nearest-first to the corner asked for", function()
        local pts = Bot.husk_points(4, corner_xz(3))
        for i = 2, #pts do
            assert.is_true(
                dist2({ pts[i - 1][1], pts[i - 1][3] }, corner_xz(3)) <= dist2({ pts[i][1], pts[i][3] }, corner_xz(3))
            )
        end
    end)

    it("the corner choice is layout-aware: the most husks within reach", function()
        State.husks = {
            h1 = { guid = "a", position = { 8, 1, -9 }, active = true },
            h2 = { guid = "b", position = { 6, 1, -6 }, active = true }, -- 12.7" from corner 3
            h3 = { guid = "c", position = { -9, 1, 9 }, active = true },
        }
        local answers = Bot.decision_answers({ type = "deployment_zone_choice", player_key = "player2", context = {} })
        assert.are.equal(3, answers[1].value)
        assert.are.equal(4, #answers)
    end)

    it("F8: the engine's own pairing is the opposite corner the bot assumes", function()
        for z = 1, 4 do
            State.deployment_zone = nil
            Bidding._ask_deployment_zone("player2", "player1", "player2", function() end)
            State.resolve_decision(z)
            assert.are.equal(Bot.opposite_zone(z), State.deployment_zone.player1, "zone " .. z)
        end
    end)

    it("F8: a corner whose diagonal hands the opponent as many husks scores nothing", function()
        -- Two husks by corner 1 (15,15), two by its diagonal 4 (-15,-15), one
        -- by corner 2 (-15,15): only corner 2 is a net gain.
        State.husks = {
            a = { position = { 8, 1, 9 }, active = true },
            b = { position = { 9, 1, 4 }, active = true },
            c = { position = { -8, 1, -9 }, active = true },
            d = { position = { -9, 1, -4 }, active = true },
            e = { position = { -8, 1, 8 }, active = true },
        }
        local answers = Bot.decision_answers({ type = "deployment_zone_choice", player_key = "player2", context = {} })
        assert.are.equal(2, answers[1].value)
    end)

    it("T5: equal net counts -- the nearer husks win", function()
        State.husks = {
            a = { position = { 10, 1, 10 }, active = true }, -- 7.1 from corner 1
            b = { position = { -6, 1, 6 }, active = true }, -- 12.7 from corner 2
        }
        local answers = Bot.decision_answers({ type = "deployment_zone_choice", player_key = "player2", context = {} })
        assert.are.equal(1, answers[1].value)
        State.husks.a.position = { 4, 1, 4 } -- 15.6: out of reach of corner 1
        State.husks.c = { position = { -9, 1, 9 }, active = true } -- corner 2 now holds two
        answers = Bot.decision_answers({ type = "deployment_zone_choice", player_key = "player2", context = {} })
        assert.are.equal(2, answers[1].value)
    end)

    it("T5: a husk that is not active does not count", function()
        State.husks = {
            a = { position = { 10, 1, 10 }, active = false },
            b = { position = { -10, 1, 10 }, active = true },
        }
        local answers = Bot.decision_answers({ type = "deployment_zone_choice", player_key = "player2", context = {} })
        assert.are.equal(2, answers[1].value)
    end)

    it("no husks: the first offered corner", function()
        State.husks = {}
        local answers = Bot.decision_answers({ type = "deployment_zone_choice", player_key = "player2", context = {} })
        assert.are.same({ 1, 2, 3, 4 }, {
            answers[1].value,
            answers[2].value,
            answers[3].value,
            answers[4].value,
        })
    end)
end)

-- =========================================================================
describe("S85 BOT3-s -- the placement seat gate", function()
    it("a human dragging the bot's piece on the bot's turn is refused, once, and sent home", function()
        terrain_turn()
        objs.BIG.pos = { x = 0, y = 1.1, z = 0 }
        onObjectDrop("Red", objs.BIG)
        assert.is_nil(State.placement.pending_drop)
        assert.are.same(BIG_TRAY, { objs.BIG.pos.x, objs.BIG.pos.y, objs.BIG.pos.z })
        assert.are.equal(1, #lines_with("Blue (Bot)"))
    end)

    it("a human husk on the bot's husk turn is refused", function()
        husk_turn()
        objs.HA.pos = { x = 0, y = 1, z = 0 }
        onObjectDrop("Red", objs.HA)
        assert.is_nil(State.placement.pending_drop)
        assert.are.equal(1, #lines_with("Blue (Bot)"))
        assert.are.same({ -20, 1, 0 }, { objs.HA.pos.x, objs.HA.pos.y, objs.HA.pos.z }, "G14: sent home")
    end)

    it("a human's own piece on the human's turn is accepted", function()
        terrain_turn({ turn = 1 })
        objs.RED.pos = { x = 0, y = 1.1, z = 0 }
        onObjectDrop("Red", objs.RED)
        assert.is_not_nil(State.placement.pending_drop)
        assert.are.equal("RED", State.placement.pending_drop.guid)
    end)

    it("a human husk on the human's husk turn is accepted", function()
        husk_turn({ turn = 1 })
        objs.HA.pos = { x = 0, y = 1, z = 0 }
        onObjectDrop("Red", objs.HA)
        assert.is_not_nil(State.placement.pending_drop)
    end)

    it("no bot seat: hot seat is unchanged (a coloured drop on turn 2 counts)", function()
        terrain_turn({ no_bot = true })
        objs.BIG.pos = { x = 0, y = 1.1, z = 0 }
        onObjectDrop("Red", objs.BIG)
        assert.is_not_nil(State.placement.pending_drop)
    end)

    it("a colourless (scripted) drop is let through, the BOT-l convention", function()
        terrain_turn()
        objs.BIG.pos = { x = 0, y = 1.1, z = 0 }
        onObjectDrop(nil, objs.BIG)
        assert.is_not_nil(State.placement.pending_drop)
    end)

    it("the carried piece dropped with the WRONG colour is still refused", function()
        terrain_turn()
        Bot._carrying = { guid = "BIG", colour = "Blue", token = {}, ticks = 0 }
        Placement._show_keepout_lines()
        objs.BIG.pos = { x = 0, y = 1.1, z = 0 }
        onObjectDrop("Red", objs.BIG)
        assert.is_nil(State.placement.pending_drop)
        assert.is_true(Placement._keepout_visible, "the bot's carry rings are not the human's to take down")
    end)

    it("T6: the guid half -- another piece dropped with the bot's own colour mid-carry is refused", function()
        terrain_turn()
        Bot._carrying = { guid = "BIG", colour = "Blue", token = {}, ticks = 0 }
        -- The size-order gate would refuse SMALL on its own; open it so only
        -- the seat gate's guid term stands between SMALL and a pending drop.
        local real = Placement.check_size_order
        Placement.check_size_order = function()
            return true
        end
        objs.SMALL.pos = { x = 0, y = 1.1, z = 0 }
        onObjectDrop("Blue", objs.SMALL)
        Placement.check_size_order = real
        assert.is_nil(State.placement.pending_drop)
        assert.are.equal(1, #lines_with("places its own pieces"))
    end)

    it("M16: a late callback of a carry the tick already abandoned does nothing", function()
        terrain_turn()
        _tts_mock.wait_time_defer(true)
        act_tick() -- the carry starts; its flight callback is parked
        Bot._carrying.ticks = Bot.CARRY_TICK_CAP
        -- S98 fix round: the cap counts only ticks in which the flight made no
        -- write, so mark the writes so far as already seen (no progress since).
        Bot._carrying.seen_writes = Bot._carrying.fl and Bot._carrying.fl.writes
        Bot._cooldown = 5
        Bot.tick() -- abandons: the piece goes home
        assert.are.equal("abandoned", Bot._last_carry.outcome)
        while _tts_mock.wait_time_pending() > 0 do
            _tts_mock.wait_time_step()
        end
        _tts_mock.wait_settle()
        assert.is_nil(State.placement.pending_drop)
        assert.are.same(BIG_TRAY, { objs.BIG.pos.x, objs.BIG.pos.y, objs.BIG.pos.z })
        assert.are.equal("abandoned", Bot._last_carry.outcome)
    end)

    it("T4: a refused human drop leaves the rings up while the bot's drop awaits its confirm", function()
        husk_turn()
        Bot._carrying = nil
        Bot.tick() -- inline carry: HA is pending, the rings are up
        local pd = State.placement.pending_drop
        assert.are.equal("HA", pd.guid)
        assert.is_true(Placement._keepout_visible)
        objs.HB.pos = { x = 0, y = 1, z = 0 }
        onObjectDrop("Red", objs.HB)
        assert.is_true(Placement._keepout_visible)
        assert.are.equal(pd, State.placement.pending_drop)
    end)

    -- F1 (r2's repro, as specs): a human re-drops the bot's PENDING piece.
    it("F1: the bot's pending terrain re-dropped by the human goes back to its PENDING spot", function()
        terrain_turn()
        act_tick()
        local pd = State.placement.pending_drop
        assert.are.equal("BIG", pd.guid)
        objs.BIG.pos = { x = 5, y = 1.1, z = 5 }
        onObjectDrop("Red", objs.BIG)
        assert.are.same({ pd.position[1], pd.position[3] }, { objs.BIG.pos.x, objs.BIG.pos.z })
        assert.is_true(tick_until(function()
            return State.placement.pending_drop == nil
        end, 10))
        local reg = State.terrain_pieces[1]
        assert.are.same({ reg.footprint.origin[1], reg.footprint.origin[2] }, { objs.BIG.pos.x, objs.BIG.pos.z })
    end)

    it("F1: the bot's pending husk re-dropped by the human: registry and object agree", function()
        husk_turn()
        Bot.tick()
        local g = State.placement.pending_drop.guid
        objs[g].pos = { x = 0, y = 1, z = 0 }
        onObjectDrop("Red", objs[g])
        assert.is_true(tick_until(function()
            return State.placement.pending_drop == nil
        end, 10))
        local n = 0
        for _, h in pairs(State.husks) do
            n = n + 1
            assert.are.same({ h.position[1], h.position[3] }, { objs[g].pos.x, objs[g].pos.z })
        end
        assert.are.equal(1, n)
    end)

    -- Fix round 3: the off-mat early-out now sees a PENDING piece. The bot's
    -- pending piece dragged off the mat by the human is not the human's to
    -- withdraw: it goes back to its pending spot, and the bot's confirm
    -- registers it where it lies.
    it("F1: the bot's pending piece dragged OFF the mat by the human goes back to its pending spot", function()
        terrain_turn()
        act_tick()
        local pd = State.placement.pending_drop
        objs.BIG.pos = { x = 30, y = 1.1, z = 19 }
        onObjectDrop("Red", objs.BIG)
        assert.are.equal(pd, State.placement.pending_drop)
        assert.are.same({ pd.position[1], pd.position[3] }, { objs.BIG.pos.x, objs.BIG.pos.z })
        tick_until(function()
            return State.placement.pending_drop == nil
        end, 10)
        assert.are.equal(1, #State.terrain_pieces)
    end)

    -- Fix round 3, item 1 (v2 finding 1): change of mind. The human's pending
    -- piece A dragged back to the tray (off the mat) withdraws A's pending
    -- drop, so B can be dropped without a Cancel click first.
    it("R3-1: a human's pending piece dragged back to its tray withdraws the drop; B then counts", function()
        terrain_turn({ turn = 1 })
        State.terrain_trays.player1.terrain_2 =
            { guid = "RED2", tray_pos = { -2, 1.1, -19 }, size = "piece_2", size_area = 4.8, index = 2 }
        piece("RED2", { -2, 1.1, -19 }, { 2, 2 })
        objs.RED.pos = { x = 0, y = 1.1, z = 0 }
        onObjectDrop("Red", objs.RED)
        assert.are.equal("RED", State.placement.pending_drop.guid)
        objs.RED.pos = { x = -8, y = 1.1, z = -19 } -- back in the tray
        onObjectDrop("Red", objs.RED)
        assert.is_nil(State.placement.pending_drop)
        assert.is_nil(UI_Decision._placement_pending, "the HUD prompt went with it")
        objs.RED2.pos = { x = 8, y = 1.1, z = 0 }
        onObjectDrop("Red", objs.RED2)
        assert.are.equal("RED2", State.placement.pending_drop.guid)
        assert.are.equal(0, #lines_with("already waiting"))
    end)

    -- Fix round 3, item 2 (v2 finding 2): an arbitration Allow that the
    -- moved-check turns into a cancel hands the seat back to the placer, as an
    -- explicit cancel does.
    it("R3-2: an Allow on a husk that moved away cancels AND returns the seat to the placer", function()
        husk_turn({ turn = 1 })
        State.bot_players = {}
        State.terrain_pieces = {
            {
                guid = "U",
                regions = {},
                footprint = Geometry.obb_footprint({ x = 0, y = 1, z = 0 }, { x = 4, y = 1, z = 4 }, 0),
            },
        }
        objs.HA.pos = { x = 0, y = 1, z = 0 }
        onObjectDrop("Red", objs.HA)
        local pd = State.placement.pending_drop
        assert.is_true(pd.requires_arbitration)
        local switched = {}
        local real = Bridge.switch_seat_for_player
        Bridge.switch_seat_for_player = function(pk)
            table.insert(switched, pk)
        end
        objs.HA.pos = { x = 0, y = 1, z = 3 } -- knocked 3" away before the Allow
        UI_Decision.resolve_placement_confirm("confirm")
        Bridge.switch_seat_for_player = real
        assert.is_nil(State.placement.pending_drop)
        assert.is_nil(next(State.husks))
        assert.are.same({ "player1" }, switched)
        assert.are.equal(1, State.placement.turn)
    end)

    -- Fix round 3, item 3 (v2 finding 3): the right message while one is
    -- pending -- a non-owned piece is "Not your terrain piece", and the
    -- refusal keeps the pending piece's rings.
    it("R3-3: a non-owned piece dropped while one is pending gets the ownership message", function()
        terrain_turn({ turn = 1, no_bot = true })
        objs.RED.pos = { x = 0, y = 1.1, z = 0 }
        onObjectDrop("Red", objs.RED)
        Placement._show_keepout_lines()
        objs.BIG.pos = { x = 8, y = 1.1, z = 0 }
        onObjectDrop("Red", objs.BIG) -- Blue's piece, on Red's turn
        assert.are.equal(1, #lines_with("Not your terrain piece"))
        assert.are.equal(0, #lines_with("already waiting"))
        assert.are.equal("RED", State.placement.pending_drop.guid)
        assert.is_true(Placement._keepout_visible, "the pending piece's rings stay")
    end)

    it("R3-3: an early husk while a terrain piece is pending gets the stage message, rings kept", function()
        terrain_turn({ turn = 1, no_bot = true })
        State.husk_tray = { HA = { position = { x = -20, y = 1, z = 0 }, rotation_y = 0 } }
        piece("HA", { -20, 1, 0 }, { 0.8, 0.8 })
        objs.RED.pos = { x = 0, y = 1.1, z = 0 }
        onObjectDrop("Red", objs.RED)
        Placement._show_keepout_lines()
        objs.HA.pos = { x = 8, y = 1, z = 8 }
        onObjectDrop("Red", objs.HA)
        assert.are.equal(1, #lines_with("Husks go down after all terrain"))
        assert.are.equal(0, #lines_with("already waiting"))
        assert.is_true(Placement._keepout_visible)
    end)

    -- Fix round 4 (ruling BOT3-ctl-5): `pending_drop.position` is the RELEASE
    -- point, and a hand drop can slide on. A piece that moved past the
    -- tolerance but rests ON THE MAT is re-validated where it lies: legal ->
    -- registered THERE; illegal, off the mat, not at rest, or gone -> cancelled
    -- and sent home (F1's phantom fix stands).
    local function human_drop_red_at(x, z)
        terrain_turn({ turn = 1 })
        objs.RED.pos = { x = x, y = 1.1, z = z }
        onObjectDrop("Red", objs.RED)
        assert.are.equal("RED", State.placement.pending_drop.guid)
    end

    local function registered_origin()
        local e = State.terrain_pieces[1]
        return e and { e.footprint.origin[1], e.footprint.origin[2] } or nil
    end

    it("R4: a human piece that slid 1 inch to a LEGAL spot registers where it rests", function()
        human_drop_red_at(0, 0)
        objs.RED.pos = { x = 1, y = 1.1, z = 0 }
        UI_Decision.resolve_placement_confirm("confirm")
        assert.is_nil(State.placement.pending_drop)
        assert.are.same({ 1, 0 }, registered_origin())
        assert.are.equal(1, #lines_with("where the piece came to rest"))
        assert.are.equal(2, State.placement.turn, "a registration passes the turn")
    end)

    it("R4: a slide to an ILLEGAL spot (into a deployment zone) cancels and sends the piece home", function()
        human_drop_red_at(0, 0)
        objs.RED.pos = { x = 12, y = 1.1, z = 12 }
        UI_Decision.resolve_placement_confirm("confirm")
        assert.is_nil(State.placement.pending_drop)
        assert.are.equal(0, #State.terrain_pieces)
        assert.are.same({ -8, 1.1, -19 }, { objs.RED.pos.x, objs.RED.pos.y, objs.RED.pos.z })
        assert.are.equal(1, State.placement.turn, "a cancel does not pass the turn")
    end)

    it("R4: a slid piece not yet at rest is cancelled, not judged mid-slide", function()
        human_drop_red_at(0, 0)
        objs.RED.pos = { x = 1, y = 1.1, z = 0 }
        objs.RED.resting = false
        UI_Decision.resolve_placement_confirm("confirm")
        assert.are.equal(0, #State.terrain_pieces)
    end)

    it("R4: the phantom (piece back in its tray, no drop event) still cancels", function()
        human_drop_red_at(0, 0)
        objs.RED.pos = { x = -8, y = 1.1, z = -19 }
        UI_Decision.resolve_placement_confirm("confirm")
        assert.are.equal(0, #State.terrain_pieces)
        assert.are.equal(1, #lines_with("no longer where it was dropped"))
    end)

    it("R4: a destroyed pending piece cancels (no object to register)", function()
        human_drop_red_at(0, 0)
        objs.RED.destroyed = true
        UI_Decision.resolve_placement_confirm("confirm")
        assert.is_nil(State.placement.pending_drop)
        assert.are.equal(0, #State.terrain_pieces)
    end)

    it("R4: the re-validation is at the piece's CURRENT yaw", function()
        -- 26" long along x: legal at yaw 0 at the centre; turned 90 it runs
        -- z -13..13 at x = 1 -- into nothing illegal -- so use a spot where
        -- only the yaw decides: x = 9, where 26 along x leaves the board.
        terrain_turn({ turn = 1 })
        objs.RED.getBoundsNormalized = function()
            return { size = { x = 26, y = 0.5, z = 2 }, center = objs.RED.getPosition() }
        end
        objs.RED.pos = { x = 0, y = 1.1, z = 0 }
        onObjectDrop("Red", objs.RED)
        objs.RED.pos = { x = 0, y = 1.1, z = 3 }
        objs.RED.rot.y = 90 -- now 26 along z: z -10..16, off the board
        UI_Decision.resolve_placement_confirm("confirm")
        assert.are.equal(0, #State.terrain_pieces)
    end)

    it("R4: a human husk that slid to a legal spot registers there; onto another husk's ring it cancels", function()
        husk_turn({ turn = 1 })
        State.bot_players = {}
        objs.HA.pos = { x = 0, y = 1, z = 0 }
        onObjectDrop("Red", objs.HA)
        objs.HA.pos = { x = 1, y = 1, z = 0 }
        UI_Decision.resolve_placement_confirm("confirm")
        local _, h = next(State.husks)
        assert.are.same({ 1, 0 }, { h.position[1], h.position[3] })
        -- The next husk slides to within 10.8" of the first: illegal.
        State.placement.turn = 1
        objs.HB.pos = { x = 0, y = 1, z = 12 }
        onObjectDrop("Red", objs.HB)
        assert.are.equal("HB", State.placement.pending_drop.guid)
        objs.HB.pos = { x = 1, y = 1, z = 8 }
        UI_Decision.resolve_placement_confirm("confirm")
        local n = 0
        for _ in pairs(State.husks) do
            n = n + 1
        end
        assert.are.equal(1, n)
        assert.are.same({ -20, 1, 2 }, { objs.HB.pos.x, objs.HB.pos.y, objs.HB.pos.z })
    end)

    it(
        "R4: a husk that slid ONTO an unknown (region-less) piece is cancelled, never arbitrated by the back door",
        function()
            husk_turn({ turn = 1 })
            State.bot_players = {}
            State.terrain_pieces = {
                {
                    guid = "U",
                    regions = {},
                    footprint = Geometry.obb_footprint({ x = 6, y = 1, z = 0 }, { x = 4, y = 1, z = 4 }, 0),
                },
            }
            objs.HA.pos = { x = 0, y = 1, z = 0 }
            onObjectDrop("Red", objs.HA)
            assert.is_false(State.placement.pending_drop.requires_arbitration)
            objs.HA.pos = { x = 6, y = 1, z = 0 } -- slid onto the unknown piece
            UI_Decision.resolve_placement_confirm("confirm")
            assert.is_nil(next(State.husks))
            assert.is_nil(State.placement.pending_drop)
        end
    )

    -- Fix round 5 (v2 finding 4): a terrain piece ROTATED in place past
    -- PENDING_YAW_TOLERANCE is "moved" too, and is re-judged at its live yaw.
    it("R5: rotated in place to a legal yaw -> registered with the NEW yaw's footprint", function()
        human_drop_red_at(0, 0) -- 6 wide in x, 4 deep in z
        objs.RED.rot.y = 90
        UI_Decision.resolve_placement_confirm("confirm")
        local e = State.terrain_pieces[1]
        assert.is_not_nil(e)
        local b = e.footprint.bounds
        assert.is_true(math.abs((b.max_x - b.min_x) - 4) < 1e-6, "now 4 wide in x")
        assert.is_true(math.abs((b.max_z - b.min_z) - 6) < 1e-6, "and 6 deep in z")
        assert.are.equal(1, #lines_with("where the piece came to rest"))
    end)

    it("R5: rotated in place into an illegal overlap -> cancelled and sent home", function()
        terrain_turn({ turn = 1 })
        -- A placed piece at z 5..7: at yaw 0 RED (z -2..2) is exactly 3" off it.
        State.terrain_pieces = {
            { guid = "X", footprint = Geometry.obb_footprint({ x = 0, y = 1, z = 6 }, { x = 2, y = 1, z = 2 }, 0) },
        }
        objs.RED.pos = { x = 0, y = 1.1, z = 0 }
        onObjectDrop("Red", objs.RED)
        assert.are.equal("RED", State.placement.pending_drop.guid)
        objs.RED.rot.y = 90 -- z -3..3: 2" from it
        UI_Decision.resolve_placement_confirm("confirm")
        assert.is_nil(State.placement.pending_drop)
        assert.are.equal(1, #State.terrain_pieces, "only the old piece")
        assert.are.same({ -8, 1.1, -19 }, { objs.RED.pos.x, objs.RED.pos.y, objs.RED.pos.z })
    end)

    it("R5: the yaw compares across the 0/360 wrap (359 -> 1 is 2 degrees: unchanged)", function()
        terrain_turn({ turn = 1 })
        objs.RED.rot.y = 359
        objs.RED.pos = { x = 0, y = 1.1, z = 0 }
        onObjectDrop("Red", objs.RED)
        objs.RED.rot.y = 1
        UI_Decision.resolve_placement_confirm("confirm")
        assert.are.equal(1, #State.terrain_pieces)
        assert.are.equal(359, State.terrain_pieces[1].footprint.rotation_y, "the pending footprint, as dropped")
        assert.are.equal(0, #lines_with("where the piece came to rest"))
    end)

    it("R5: the yaw tolerance value -- 2 degrees keeps the drop, 4 degrees re-judges it", function()
        assert.are.equal(3, Placement.PENDING_YAW_TOLERANCE)
        for _, case in ipairs({ { 2, 0 }, { 4, 1 } }) do
            Terrain.reset()
            said = {}
            human_drop_red_at(0, 0)
            objs.RED.rot.y = case[1]
            UI_Decision.resolve_placement_confirm("confirm")
            assert.are.equal(1, #State.terrain_pieces)
            assert.are.equal(case[2], #lines_with("where the piece came to rest"), case[1] .. " degrees")
        end
    end)

    it("C3: a slide purely along z is seen (registered at the new z)", function()
        human_drop_red_at(0, 0)
        objs.RED.pos = { x = 0, y = 1.1, z = 4 }
        UI_Decision.resolve_placement_confirm("confirm")
        assert.are.same({ 0, 4 }, registered_origin())
    end)

    it(
        "C1: the threshold is the tolerance -- 0.49 keeps the release point, 0.51 is re-judged where it rests",
        function()
            assert.are.equal(0.5, Placement._tolerance())
            for _, case in ipairs({ { 0.49, 0 }, { 0.51, 0.51 } }) do
                Terrain.reset()
                human_drop_red_at(0, 0)
                objs.RED.pos = { x = case[1], y = 1.1, z = 0 }
                UI_Decision.resolve_placement_confirm("confirm")
                assert.are.same({ case[2], 0 }, registered_origin(), "moved " .. case[1])
            end
        end
    )

    it("F1 (engine): within the auto-correct tolerance (a nudge still landing) the confirm registers", function()
        terrain_turn({ turn = 1 })
        objs.RED.pos = { x = 0, y = 1.1, z = 0 }
        onObjectDrop("Red", objs.RED)
        objs.RED.pos = { x = 0.4, y = 1.1, z = 0 }
        UI_Decision.resolve_placement_confirm("confirm")
        assert.are.equal(1, #State.terrain_pieces)
    end)

    -- S92 (owner ruling 2): the terrain-drop freeze. The probe is cached per
    -- piece, so re-dropping the same piece re-poses its footprint instead of
    -- raycasting the grid again; the footprint still follows the piece.
    it("S92: a second drop of the same piece casts no ray, and its footprint follows the piece", function()
        terrain_turn({ turn = 1 })
        local saved_cast = Physics.cast
        local casts = 0
        Physics.cast = function(o)
            casts = casts + 1
            local hits = {}
            local obj = objs.RED
            if math.abs(o.origin[1] - obj.pos.x) <= 1 and math.abs(o.origin[3] - obj.pos.z) <= 1 then
                table.insert(hits, { hit_object = obj })
            end
            return hits
        end
        objs.RED.pos = { x = 0, y = 1.1, z = 0 }
        onObjectDrop("Red", objs.RED)
        local first = casts
        local fp1 = State.placement.pending_drop and State.placement.pending_drop.footprint
        objs.RED.pos = { x = 2, y = 1.1, z = 1 }
        casts = 0
        onObjectDrop("Red", objs.RED)
        local fp2 = State.placement.pending_drop and State.placement.pending_drop.footprint
        Physics.cast = saved_cast
        assert.is_true(first > 100, "fixture: the first drop raycasts (" .. first .. ")")
        assert.are.equal(0, casts, "the second drop of the same piece casts no ray")
        assert.is_table(fp1, "fixture: the pending drop carries its footprint")
        assert.is_table(fp2)
        assert.is_near(fp1.bounds.min_x + 2, fp2.bounds.min_x, 1e-6, "re-posed by the move")
        assert.is_near(fp1.bounds.min_z + 1, fp2.bounds.min_z, 1e-6)
        assert.is_true(fp2.bounds.max_x - fp2.bounds.min_x < 3, "the probed 2x2 core, not the 6x4 bounds")
    end)

    -- F6: a second piece while one is pending, on ANY turn.
    it("F6: on a human turn, a second piece while one is pending is refused and sent home", function()
        terrain_turn({ turn = 1 })
        State.terrain_trays.player1.terrain_2 =
            { guid = "RED2", tray_pos = { -2, 1.1, -19 }, size = "piece_2", size_area = 4.8, index = 2 }
        piece("RED2", { -2, 1.1, -19 }, { 2, 2 })
        objs.RED.pos = { x = 0, y = 1.1, z = 0 }
        onObjectDrop("Red", objs.RED)
        local pd = State.placement.pending_drop
        Placement._show_keepout_lines()
        objs.RED2.pos = { x = 8, y = 1.1, z = 0 }
        assert.is_true(Placement._handle_drop(objs.RED2, "Red"), "S7: the refusal consumes the drop")
        assert.is_true(Placement._keepout_visible, "S4: A's rings stay")
        assert.are.equal(pd, State.placement.pending_drop)
        assert.are.same({ -2, 1.1, -19 }, { objs.RED2.pos.x, objs.RED2.pos.y, objs.RED2.pos.z })
        assert.are.equal(1, #lines_with("already waiting"))
        -- Re-dropping the SAME pending piece still moves the pending drop.
        objs.RED.pos = { x = 2, y = 1.1, z = 0 }
        onObjectDrop("Red", objs.RED)
        assert.are.equal(2, State.placement.pending_drop.position[1])
    end)

    it("F6: on a bot turn, a scripted second husk while the bot's is pending is refused", function()
        husk_turn()
        Bot.tick()
        local pd = State.placement.pending_drop
        assert.is_not_nil(pd)
        local other = (pd.guid == "HA") and "HB" or "HA"
        objs[other].pos = { x = 0, y = 1, z = 0 }
        onObjectDrop(nil, objs[other]) -- colourless: passes the seat gate
        assert.are.equal(pd, State.placement.pending_drop)
        assert.are.same({ -20, 1 }, { objs[other].pos.x, objs[other].pos.y })
    end)

    it("a refused human drop with no bot carry takes the rings down", function()
        terrain_turn()
        Placement._show_keepout_lines()
        objs.BIG.pos = { x = 0, y = 1.1, z = 0 }
        onObjectDrop("Red", objs.BIG)
        assert.is_false(Placement._keepout_visible)
    end)

    -- =====================================================================
    -- Stage 2 cover pass (the v3 verifier's 16 NO-COVER rows). Each example
    -- names the verifier mutation id it pins (m3 stage2_cover.md has the
    -- RED runs). Inside this describe so the helpers above are in scope.
    local function find(list, x, z, yaw)
        for _, c in ipairs(list) do
            if c.x == x and c.z == z and c.yaw == yaw then
                return c
            end
        end
        return nil
    end

    -- R2-pf-yaw: the prefilter reads the extents of the candidate's OWN yaw.
    -- A NON-square piece (the measured 6x4) turned 90 is 4 wide in x and 6
    -- deep in z, so at x = 12 it fits (12 + 2 + 0.3 = 14.3) and at z = 12 it
    -- does not (12 + 3 + 0.3 = 15.3); at yaw 0 it is the other way round.
    it("R2-pf-yaw: a rectangular piece is prefiltered with the extents of each yaw", function()
        terrain_turn()
        local st = Bot.terrain_search_new("BIG", 3)
        local base = Geometry.obb_footprint({ x = BIG_TRAY[1], y = 1, z = BIG_TRAY[3] }, { x = 6, y = 1, z = 4 }, 0)
        for _, j in ipairs(jitters(12, 0)) do
            assert.is_true(Placement.validate_terrain_placement(Geometry.transform_footprint(base, j, 90)))
        end
        assert.is_not_nil(find(st.cands, 12, 0, 90), "(12,0) at yaw 90 is legal at every jitter: kept")
        assert.is_not_nil(find(st.prefiltered, 0, 12, 90), "(0,12) at yaw 90 leaves the board: dropped")
        assert.is_not_nil(find(st.prefiltered, 12, 0, 0), "(12,0) at yaw 0 leaves the board: dropped")
        assert.is_not_nil(find(st.cands, 0, 12, 0), "(0,12) at yaw 0 fits: kept")
    end)

    -- R2-start-noreset: a (re)start drops the session's driver search.
    it("R2-start-noreset: Bot.start clears a finished terrain search", function()
        terrain_turn()
        assert.is_true(search_to_end(Bot.next_item()), "the search ends")
        assert.is_not_nil(Bot._terrain_search)
        Bot.start()
        Bot.stop()
        assert.is_nil(Bot._terrain_search)
    end)

    -- R2-sig-placement: a NEW placement (a new game) with the same piece guid
    -- and the same terrain count does not reuse the old game's search.
    it("R2-sig-placement: a finished search is not reused by the next game's placement", function()
        terrain_turn()
        assert.is_true(search_to_end(Bot.next_item()), "the search ends")
        local first = Bot._terrain_search
        local first_placement = State.placement
        terrain_turn() -- Placement.reset(): a fresh State.placement, same guid, 0 terrain down
        assert.are_not.equal(first_placement, State.placement)
        assert.is_nil(Bot._terrain_search_result("BIG"))
        Bot._terrain_search_pending(Bot.next_item())
        assert.are_not.equal(first, Bot._terrain_search)
        assert.are.equal(State.placement, Bot._terrain_search.placement)
    end)

    -- W-husk-branch, R3-withdraw-noconsume, R3-withdraw-nomsg: the husk
    -- branch's change of mind, its return value and its chat line.
    it("W-husk: a human's pending husk dragged back to the husk tray withdraws the drop; the next counts", function()
        husk_turn({ turn = 1 })
        State.bot_players = {}
        objs.HA.pos = { x = 0, y = 1, z = 0 }
        onObjectDrop("Red", objs.HA)
        assert.are.equal("HA", State.placement.pending_drop.guid)
        objs.HA.pos = { x = -20, y = 1, z = 0 } -- back in the husk tray
        assert.is_true(Placement._handle_drop(objs.HA, "Red"), "the withdraw consumes the drop")
        assert.is_nil(State.placement.pending_drop)
        assert.is_nil(UI_Decision._placement_pending, "the HUD prompt went with it")
        assert.are.equal(1, #lines_with("Placement withdrawn: the piece left the battlefield."))
        objs.HB.pos = { x = 0, y = 1, z = 12 }
        onObjectDrop("Red", objs.HB)
        assert.are.equal("HB", State.placement.pending_drop.guid)
        assert.are.equal(0, #lines_with("already waiting"))
    end)

    -- R3-withdraw-anypiece: only THE pending piece leaving the mat withdraws.
    it("R3-withdraw-anypiece: another piece shuffled in its tray leaves the pending drop alone", function()
        terrain_turn({ turn = 1 })
        State.terrain_trays.player1.terrain_2 =
            { guid = "RED2", tray_pos = { -2, 1.1, -19 }, size = "piece_2", size_area = 4.8, index = 2 }
        piece("RED2", { -2, 1.1, -19 }, { 2, 2 })
        objs.RED.pos = { x = 0, y = 1.1, z = 0 }
        onObjectDrop("Red", objs.RED)
        local pd = State.placement.pending_drop
        assert.are.equal("RED", pd.guid)
        objs.RED2.pos = { x = -3, y = 1.1, z = -19 } -- tidied inside the tray
        assert.is_false(Placement._handle_drop(objs.RED2, "Red"))
        assert.are.equal(pd, State.placement.pending_drop)
        assert.are.equal(0, #lines_with("Placement withdrawn"))
    end)

    -- R3-putback-yaw: the bot's pending piece dragged OFF the mat goes back
    -- at its pending YAW too (the off-mat twin of G12). The bot's point is a
    -- yaw-90 one, so a reset to 0 is visible.
    it("R3-putback-yaw: the bot's yaw-90 pending piece dragged off the mat comes back at yaw 90", function()
        terrain_turn()
        local real_pending, real_result = Bot._terrain_search_pending, Bot._terrain_search_result
        Bot._terrain_search_pending = function()
            return false
        end
        Bot._terrain_search_result = function()
            return { { x = 0, z = 0, yaw = 90, score = 0 } }
        end
        local ok, err = pcall(Bot.tick)
        Bot._terrain_search_pending, Bot._terrain_search_result = real_pending, real_result
        assert.is_true(ok, tostring(err))
        local pd = State.placement.pending_drop
        assert.are.equal("BIG", pd.guid)
        assert.are.equal(90, pd.rotation_y)
        objs.BIG.pos = { x = 30, y = 1.1, z = 19 }
        objs.BIG.rot.y = 37 -- the human turned it while dragging it away
        onObjectDrop("Red", objs.BIG)
        assert.are.equal(pd, State.placement.pending_drop)
        assert.are.same({ pd.position[1], pd.position[3] }, { objs.BIG.pos.x, objs.BIG.pos.z })
        assert.are.equal(90, objs.BIG.rot.y)
    end)

    -- R3-rings-carry-term: with NOTHING pending and no carry, an ownership or
    -- stage refusal takes the refused piece's rings down.
    it("R3-rings-carry-term: an ownership refusal with nothing pending takes the rings down", function()
        terrain_turn({ turn = 1, no_bot = true })
        assert.is_nil(Bot._carrying)
        Placement._show_keepout_lines()
        objs.BIG.pos = { x = 8, y = 1.1, z = 0 }
        onObjectDrop("Red", objs.BIG) -- Blue's piece, on Red's turn
        assert.are.equal(1, #lines_with("Not your terrain piece"))
        assert.is_nil(State.placement.pending_drop)
        assert.is_false(Placement._keepout_visible)
    end)

    it("R3-rings-carry-term: a stage refusal with nothing pending takes the rings down", function()
        terrain_turn({ turn = 1, no_bot = true })
        State.husk_tray = { HA = { position = { x = -20, y = 1, z = 0 }, rotation_y = 0 } }
        piece("HA", { -20, 1, 0 }, { 0.8, 0.8 })
        Placement._show_keepout_lines()
        objs.HA.pos = { x = 8, y = 1, z = 8 }
        onObjectDrop("Red", objs.HA)
        assert.are.equal(1, #lines_with("Husks go down after all terrain"))
        assert.is_false(Placement._keepout_visible)
    end)

    -- R4-gone-destroyed-here: a handle that still resolves but reports
    -- isDestroyed() is "gone" -- cancelled, not registered.
    it("R4-gone-destroyed: a pending piece whose handle says isDestroyed() cancels", function()
        human_drop_red_at(0, 0)
        _G.getObjectFromGUID = function(g) -- luacheck: ignore 122
            return objs[g] -- the dead handle still resolves
        end
        objs.RED.destroyed = true
        UI_Decision.resolve_placement_confirm("confirm")
        assert.is_nil(State.placement.pending_drop)
        assert.are.equal(0, #State.terrain_pieces)
        assert.are.equal(1, #lines_with("no longer where it was dropped"))
    end)

    -- R4-terr-pos-oldz: a re-pend updates the registered POSITION, which
    -- places the card-DB LoS regions -- a real Starcast Halls variant here.
    it("R4-terr-pos: a z-slid piece registers its position AND its card-DB regions at the new z", function()
        terrain_turn({ turn = 1 })
        local url
        for _, v in ipairs(CARD_DB["Starcast Halls"].texture_variants) do
            if v.regions and #v.regions > 0 then
                url = v.texture_url
                break
            end
        end
        assert.is_not_nil(url)
        State.terrain_trays.player1.terrain_1.card_name = "Starcast Halls"
        objs.RED.getCustomObject = function()
            return { image = url }
        end
        objs.RED.pos = { x = 0, y = 1.1, z = 0 }
        onObjectDrop("Red", objs.RED)
        objs.RED.pos = { x = 0, y = 1.1, z = 4 }
        UI_Decision.resolve_placement_confirm("confirm")
        local e = State.terrain_pieces[1]
        assert.is_not_nil(e)
        assert.are.equal(4, e.position[3])
        assert.is_true(#e.regions > 0)
        local b = e.footprint.bounds
        for _, r in ipairs(e.regions) do
            for _, v in ipairs(r.polygon) do
                assert.is_true(
                    v[2] >= b.min_z - 1e-6 and v[2] <= b.max_z + 1e-6,
                    "region vertex off the piece, z=" .. v[2]
                )
            end
        end
    end)

    -- R4-husk-unknown-r0: the unknown-terrain check uses the husk's BASE, so
    -- a rim-only overlap (centre outside the piece) still cancels.
    it("R4-husk-unknown-radius: a husk whose rim slid onto an unknown piece is cancelled", function()
        husk_turn({ turn = 1 })
        State.bot_players = {}
        State.terrain_pieces = {
            {
                guid = "U",
                regions = {},
                footprint = Geometry.obb_footprint({ x = 6, y = 1, z = 0 }, { x = 4, y = 1, z = 4 }, 0),
            },
        }
        objs.HA.pos = { x = 0, y = 1, z = 0 }
        onObjectDrop("Red", objs.HA)
        assert.is_false(State.placement.pending_drop.requires_arbitration)
        -- Centre 0.2" outside the piece's x = 4 edge; the 0.4" base reaches in.
        assert.is_false(Geometry.point_in_footprint({ 3.8, 0 }, State.terrain_pieces[1].footprint))
        assert.is_true(Placement.validate_husk_placement({ 3.8, 1, 0 }), "only the unknown-terrain check refuses it")
        objs.HA.pos = { x = 3.8, y = 1, z = 0 }
        UI_Decision.resolve_placement_confirm("confirm")
        assert.is_nil(next(State.husks))
        assert.is_nil(State.placement.pending_drop)
    end)

    -- R5-wrap-oneway / R5-wrap-180sym: the yaw delta in BOTH directions, and a
    -- half turn is a turn (no symmetry assumed).
    it("R5-wrap mirror: 1 -> 359 is 2 degrees, unchanged", function()
        assert.are.equal(2, Placement._yaw_delta(359, 1))
        assert.are.equal(2, Placement._yaw_delta(1, 359))
        terrain_turn({ turn = 1 })
        objs.RED.rot.y = 1
        objs.RED.pos = { x = 0, y = 1.1, z = 0 }
        onObjectDrop("Red", objs.RED)
        objs.RED.rot.y = 359
        UI_Decision.resolve_placement_confirm("confirm")
        assert.are.equal(1, #State.terrain_pieces)
        assert.are.equal(1, State.terrain_pieces[1].footprint.rotation_y, "the pending footprint, as dropped")
        assert.are.equal(0, #lines_with("where the piece came to rest"))
    end)

    it("R5-wrap 180: a half turn in place is re-judged at the new yaw", function()
        assert.are.equal(180, Placement._yaw_delta(0, 180))
        assert.are.equal(180, Placement._yaw_delta(270, 90))
        human_drop_red_at(0, 0)
        objs.RED.rot.y = 180
        UI_Decision.resolve_placement_confirm("confirm")
        assert.are.equal(1, #State.terrain_pieces)
        assert.are.equal(180, State.terrain_pieces[1].footprint.rotation_y)
        assert.are.equal(1, #lines_with("where the piece came to rest"))
    end)

    -- S7-F6-consumed-husk: the husk branch's F6 refusal consumes the drop.
    it("S7 husk: a second husk while one is pending is refused, sent home, and the drop consumed", function()
        husk_turn({ turn = 1 })
        State.bot_players = {}
        objs.HA.pos = { x = 0, y = 1, z = 0 }
        onObjectDrop("Red", objs.HA)
        local pd = State.placement.pending_drop
        assert.are.equal("HA", pd.guid)
        objs.HB.pos = { x = 0, y = 1, z = 12 }
        assert.is_true(Placement._handle_drop(objs.HB, "Red"), "S7: the refusal consumes the drop")
        assert.are.equal(pd, State.placement.pending_drop)
        assert.are.same({ -20, 1, 2 }, { objs.HB.pos.x, objs.HB.pos.y, objs.HB.pos.z })
        assert.are.equal(1, #lines_with("already waiting"))
    end)
end)
