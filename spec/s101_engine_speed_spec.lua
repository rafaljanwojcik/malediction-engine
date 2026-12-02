-- S101: the engine's PURE speedups. Each has a switch that defaults ON and
-- keeps the pre-S101 path callable; every example here compares the two.
--
--   EV  Events.SORT_CACHE -- the sorted handler order every fire uses is
--       memoised per event and VALIDATED BY CONTENT on every read (entry
--       identity and order, each entry's priority / owner / seq, initiative).
--   TB  Terrain.BROAD_PHASE -- the exact box rejects in
--       circle_overlaps_region / segment_blocked_by_region and the inline read
--       of _ensure_region_footprint's cache hit in those two and
--       band_blocked_by_region.
--   SH  Movement.SEARCH_HOIST -- the path search reads each model once a call.
--   SM  Movement.SEARCH_MEMO -- a repeated segment / waypoint question inside
--       one find_move_path call is answered from memory.
--   LI  Movement.LOS_INLINE -- the LoS model sweep without per-call closures.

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

local PRISTINE_EVENTS = Events.snapshot()

local function reset_all()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Terrain.reset()
    Bridge._base_radius_cache = {}
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
end

local SWITCHES = {
    { Events, "SORT_CACHE" },
    { Terrain, "BROAD_PHASE" },
    { Movement, "SEARCH_HOIST" },
    { Movement, "SEARCH_MEMO" },
    { Movement, "LOS_INLINE" },
}

local saved_stock = nil

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    _G.printToAll = function() end
    for _, s in ipairs(SWITCHES) do
        s[1][s[2]] = true
    end
    saved_stock = {
        sorted = Events._sorted_handlers,
        ensure = Terrain._ensure_region_footprint,
        pbm = Movement.position_blocked_by_model,
    }
end)

after_each(function()
    for _, s in ipairs(SWITCHES) do
        s[1][s[2]] = true
    end
    Events._sorted_handlers = saved_stock.sorted
    Terrain._ensure_region_footprint = saved_stock.ensure
    Movement.position_blocked_by_model = saved_stock.pbm
    _tts_mock.restore()
end)

-- ---------------------------------------------------------------- helpers

local function deep_equal(a, b)
    if rawequal(a, b) then
        return true
    end
    if type(a) ~= type(b) then
        return false
    end
    if type(a) == "number" then
        return a == b or (a ~= a and b ~= b)
    end
    if type(a) ~= "table" then
        return false
    end
    for k, v in pairs(a) do
        if not deep_equal(v, b[k]) then
            return false
        end
    end
    for k in pairs(b) do
        if a[k] == nil then
            return false
        end
    end
    return true
end

---Run `fn` with the switch ON then OFF; return both packed results.
local function both_ways(mod, key, fn)
    mod[key] = true
    local on = table.pack(fn())
    mod[key] = false
    local off = table.pack(fn())
    mod[key] = true
    return on, off
end

local function same_list(a, b)
    if #a ~= #b then
        return false
    end
    for i = 1, #a do
        if not rawequal(a[i], b[i]) then
            return false
        end
    end
    return true
end

-- The fire order an event uses now, memoised path vs a fresh sort.
local function assert_order_fresh(name, also)
    local memo = Events._fire_order(name, also)
    local fresh = Events._sorted_handlers_uncached(name, also)
    assert.is_true(same_list(memo, fresh), "memoised order of " .. name .. " is the fresh sort")
    return memo
end

-- The recording handlers write here; `order()` starts a fresh one.
local LOG = {}

---Register a recording handler: it appends its tag to LOG on every call.
local function rec(_, name, tag, opts)
    opts = opts or {}
    opts.source_id = opts.source_id or tag
    Events.on(name, function()
        table.insert(LOG, tag)
    end, opts)
end

-- ========================================================================
-- EV. The sorted-order memo
-- ========================================================================

describe("S101 EV: Events.SORT_CACHE", function()
    local log = nil
    before_each(function()
        log = {}
        rec(log, "ev", "p1_a", { owner = "player1" })
        rec(log, "ev", "p2_a", { owner = "player2" })
        rec(log, "ev", "un_a", {})
        rec(log, "ev", "p1_hi", { owner = "player1", priority = 1 })
        rec(log, "ev", "p2_lo", { owner = "player2", priority = 4 })
    end)

    -- the tags in the order a real fire runs them
    local function order()
        LOG = {}
        Events.fire("ev")
        return LOG
    end

    it("EV1. the memo hands back the SAME frozen order while nothing changed", function()
        local a = Events._fire_order("ev")
        local b = Events._fire_order("ev")
        assert.is_true(rawequal(a, b), "a second fire reuses the memo")
        assert.is_true(same_list(a, Events._sorted_handlers_uncached("ev")))
        assert.is_table(Events._sort_cache.ev)
    end)

    it("EV2. switch off = the old path: a fresh sort every call, the memo untouched", function()
        Events.SORT_CACHE = false
        Events._sort_cache = {}
        local a = Events._fire_order("ev")
        local b = Events._fire_order("ev")
        assert.is_false(rawequal(a, b))
        assert.is_true(same_list(a, b))
        assert.is_nil(Events._sort_cache.ev)
        assert.are.same({ "p1_hi", "p1_a", "p2_a", "un_a", "p2_lo" }, order())
    end)

    it("EV3. Events.on between fires: the new handler joins in its sorted place", function()
        assert_order_fresh("ev")
        rec(log, "ev", "p1_b", { owner = "player1" })
        assert_order_fresh("ev")
        assert.are.same({ "p1_hi", "p1_a", "p1_b", "p2_a", "un_a", "p2_lo" }, order())
    end)

    it("EV4. Events.off between fires: the removed handler is gone", function()
        assert_order_fresh("ev")
        Events.off("p2_a")
        assert_order_fresh("ev")
        assert.are.same({ "p1_hi", "p1_a", "un_a", "p2_lo" }, order())
    end)

    it("EV4b. removing the LAST handler (the new input is a prefix of the memoised one) is seen", function()
        assert_order_fresh("ev")
        Events.off("p2_lo")
        assert.are.equal(4, #assert_order_fresh("ev"))
        assert.are.same({ "p1_hi", "p1_a", "p2_a", "un_a" }, order())
    end)

    it("EV5. Events.set_owner between fires: the re-owned handler changes bucket", function()
        assert_order_fresh("ev")
        Events.set_owner("p2_a", "player1")
        assert_order_fresh("ev")
        assert.are.same({ "p1_hi", "p1_a", "p2_a", "un_a", "p2_lo" }, order())
        Events.set_owner("p1_a", "")
        assert_order_fresh("ev")
        assert.are.same({ "p1_hi", "p2_a", "p1_a", "un_a", "p2_lo" }, order())
    end)

    it(
        "EV6. an entry's priority / owner / seq written IN PLACE is seen (no writer has to remember the memo)",
        function()
            assert_order_fresh("ev")
            local entries = Events._handlers.ev
            entries[5].priority = 0 -- p2_lo jumps to the front
            assert_order_fresh("ev")
            assert.are.same({ "p2_lo", "p1_hi", "p1_a", "p2_a", "un_a" }, order())
            entries[3].owner = "player1" -- un_a joins the initiative bucket
            assert_order_fresh("ev")
            assert.are.same({ "p2_lo", "p1_hi", "p1_a", "un_a", "p2_a" }, order())
            entries[1].seq = 10 ^ 9 -- p1_a now registered "last" in its bucket
            assert_order_fresh("ev")
            assert.are.same({ "p2_lo", "p1_hi", "un_a", "p1_a", "p2_a" }, order())
        end
    )

    it("EV7. an entry REPLACED in place (same length) is seen", function()
        assert_order_fresh("ev")
        local list = Events._handlers.ev
        local copy = {}
        for k, v in pairs(list[2]) do
            copy[k] = v
        end
        copy.priority = 1
        list[2] = copy -- p2_a, same seq, now priority 1
        local memo = assert_order_fresh("ev")
        assert.is_true(rawequal(memo[2], copy))
    end)

    it("EV8. initiative flipped between fires: the other seat's bucket goes first", function()
        assert.are.same({ "p1_hi", "p1_a", "p2_a", "un_a", "p2_lo" }, order())
        State.initiative = "player2"
        assert_order_fresh("ev")
        assert.are.same({ "p1_hi", "p2_a", "p1_a", "un_a", "p2_lo" }, order())
    end)

    it("EV9. Events.reset clears the memo and the handlers", function()
        assert_order_fresh("ev")
        Events.reset()
        assert.are.same({}, Events._sort_cache)
        assert.are.same({}, Events._fire_order("ev"))
    end)

    it("EV10. Events.restore (a snapshot; also the load path's table swap) is seen", function()
        local snap = Events.snapshot()
        assert_order_fresh("ev")
        rec(log, "ev", "later", { owner = "player1", priority = 1 })
        assert.are.same({ "p1_hi", "later", "p1_a", "p2_a", "un_a", "p2_lo" }, order())
        Events.restore(snap)
        assert_order_fresh("ev")
        assert.are.same({ "p1_hi", "p1_a", "p2_a", "un_a", "p2_lo" }, order())
    end)

    it("EV11. Events._handlers replaced wholesale with a new list is seen", function()
        assert_order_fresh("ev")
        local list = Events._handlers.ev
        Events._handlers = { ev = { list[4], list[1] } }
        assert_order_fresh("ev")
        assert.are.same({ "p1_hi", "p1_a" }, order())
    end)

    it(
        "EV12. a handler registered mid-fire waits for the next fire; one removed mid-fire still runs this pass",
        function()
            local seen = {}
            Events.reset()
            Events.on("mf", function()
                table.insert(seen, "first")
                Events.on("mf", function()
                    table.insert(seen, "added")
                end, { source_id = "added", priority = 1 })
                Events.off("third")
            end, { source_id = "first", priority = 2 })
            Events.on("mf", function()
                table.insert(seen, "third")
            end, { source_id = "third", priority = 3 })
            Events.fire("mf")
            assert.are.same({ "first", "third" }, seen)
            seen = {}
            Events.off("first")
            Events.fire("mf")
            assert.are.same({ "added" }, seen)
            -- and the same with the memo off
            Events.reset()
            Events.SORT_CACHE = false
            local seen_off = {}
            Events.on("mf", function()
                table.insert(seen_off, "first")
                Events.on("mf", function()
                    table.insert(seen_off, "added")
                end, { source_id = "added", priority = 1 })
                Events.off("third")
            end, { source_id = "first", priority = 2 })
            Events.on("mf", function()
                table.insert(seen_off, "third")
            end, { source_id = "third", priority = 3 })
            Events.fire("mf")
            assert.are.same({ "first", "third" }, seen_off)
        end
    )

    it("EV13. a re-entrant fire of the same event leaves the outer pass's order intact", function()
        Events.reset()
        local seen = {}
        local depth = 0
        Events.on("re", function()
            table.insert(seen, "a" .. depth)
            if depth == 0 then
                depth = 1
                Events.on("re", function()
                    table.insert(seen, "z" .. depth)
                end, { source_id = "z", priority = 1 })
                Events.fire("re")
                depth = 0
            end
        end, { source_id = "a", priority = 2 })
        Events.on("re", function()
            table.insert(seen, "b" .. depth)
        end, { source_id = "b", priority = 3 })
        Events.fire("re")
        assert.are.same({ "a0", "z1", "a1", "b1", "b0" }, seen)
    end)

    it("EV14. _sorted_handlers hands out a fresh copy: mutating it changes no later fire", function()
        local copy = Events._sorted_handlers("ev")
        assert.is_false(rawequal(copy, Events._fire_order("ev")))
        table.remove(copy, 1)
        copy[#copy + 1] = "junk"
        assert_order_fresh("ev")
        assert.are.same({ "p1_hi", "p1_a", "p2_a", "un_a", "p2_lo" }, order())
    end)

    it("EV15. a REPLACED Events._sorted_handlers is honoured by every fire", function()
        local calls = 0
        local stock = Events._sorted_handlers
        Events._sorted_handlers = function(name, also)
            calls = calls + 1
            return stock(name, also)
        end
        Events.fire("ev", {})
        assert.are.equal(1, calls)
    end)

    it("EV16. `also` lists: a change in either list is seen; the key separates also-sets", function()
        local l2 = {}
        rec(l2, "ev2", "x_p1", { owner = "player1", priority = 1 })
        local merged = assert_order_fresh("ev", { "ev2" })
        assert.are.equal(6, #merged)
        rec(l2, "ev2", "y_p2", { owner = "player2", priority = 2 })
        assert.are.equal(7, #assert_order_fresh("ev", { "ev2" }))
        assert.are.equal(5, #assert_order_fresh("ev"))
        assert.are.equal(2, #assert_order_fresh("ev2"))
        Events.off("p1_a")
        assert.are.equal(6, #assert_order_fresh("ev", { "ev2" }))
        assert.are_not.equal(Events._sort_key("ev", { "ev2" }), Events._sort_key("ev"))
        assert.are_not.equal(Events._sort_key("a", { "b" }), Events._sort_key("a\1b"))
        assert.is_nil(Events._sort_key("ev", { 3 }))
    end)

    it("EV17. a NaN priority is never memoised (it could not validate) and still sorts as before", function()
        local nan = 0 / 0
        Events.reset()
        Events.on("nan", function() end, { source_id = "only", priority = nan })
        local a = Events._fire_order("nan")
        assert.are.equal(1, #a)
        assert.is_nil(Events._sort_cache.nan)
    end)

    it("EV18. effective_stat reads the same value with the memo on and off", function()
        State.add_test_unit({
            unit_id = "u",
            owner = "player1",
            card_name = "Knight of Astaris",
            position = { 0, 1, 0 },
            stats = { acc = 3, def = 12, spd = 5, rng = 0, pow = "3/1", hp = 6 },
        })
        Events.on("on_compute_stat", function(p)
            if p.stat_name == "spd" then
                p.value = p.value * 2
            end
        end, { source_id = "dbl", owner = "player1" })
        Events.on("on_compute_stat", function(p)
            if p.stat_name == "spd" then
                p.value = p.value + 1
            end
        end, { source_id = "inc", owner = "player2" })
        local on, off = both_ways(Events, "SORT_CACHE", function()
            return Combat.effective_stat("u", "spd")
        end)
        assert.are.equal(11, on[1])
        assert.are.equal(off[1], on[1])
        State.initiative = "player2" -- now +1 runs first: (5 + 1) * 2
        on, off = both_ways(Events, "SORT_CACHE", function()
            return Combat.effective_stat("u", "spd")
        end)
        assert.are.equal(12, on[1])
        assert.are.equal(off[1], on[1])
    end)
end)

-- ========================================================================
-- TB. The terrain broad phase
-- ========================================================================

local function region_piece(guid, x0, z0, x1, z1, kind)
    local poly = { { x0, z0 }, { x1, z0 }, { x1, z1 }, { x0, z1 } }
    local entry = {
        guid = guid,
        card_name = "Rock " .. guid,
        position = { (x0 + x1) / 2, 0, (z0 + z1) / 2 },
        footprint = Geometry.make_footprint({ poly }, { (x0 + x1) / 2, (z0 + z1) / 2 }, 0),
        regions = { { kind = kind or "tall", polygon = poly } },
        skills = {},
    }
    State.terrain_pieces = State.terrain_pieces or {}
    table.insert(State.terrain_pieces, entry)
    return entry
end

local TALL = { tall = true }
local ANY = { tall = true, short = true }

local function circle_both(pos, r, kinds)
    return both_ways(Terrain, "BROAD_PHASE", function()
        return Terrain.circle_overlaps_region(pos, r, kinds)
    end)
end

local function seg_both(a, b, kinds)
    return both_ways(Terrain, "BROAD_PHASE", function()
        return Terrain.segment_blocked_by_region(a, b, kinds)
    end)
end

local function band_both(a, b, r, kinds)
    return both_ways(Terrain, "BROAD_PHASE", function()
        return Terrain.band_blocked_by_region(a, b, r, kinds)
    end)
end

local function assert_same(on, off)
    assert.are.equal(off.n, on.n)
    for i = 1, math.max(on.n, off.n) do
        assert.is_true(rawequal(on[i], off[i]), "return " .. i .. " identical")
    end
end

describe("S101 TB: Terrain.BROAD_PHASE", function()
    local rock = nil
    before_each(function()
        State.terrain_pieces = {}
        rock = region_piece("rock", 2, -1, 4, 1)
        region_piece("far", 20, 20, 22, 22, "short")
    end)

    it("TB1. a circle TOUCHING the box edge (centre + r == min_x) is not rejected: tangent overlaps", function()
        local on, off = circle_both({ 1.5, 0, 0 }, 0.5, TALL)
        assert_same(on, off)
        assert.is_true(on[1])
        assert.is_true(rawequal(rock, on[2]))
    end)

    it("TB2. a circle a hair outside the box edge is rejected the same way the full test rejects it", function()
        local on, off = circle_both({ 1.5 - 1e-9, 0, 0 }, 0.5, TALL)
        assert_same(on, off)
        assert.is_false(on[1])
        -- every side of the box, at contact and a hair off
        for _, c in ipairs({
            { 4.5, 0 },
            { 4.5 + 1e-9, 0 },
            { 3, 1.5 },
            { 3, 1.5 + 1e-9 },
            { 3, -1.5 },
            { 3, -1.5 - 1e-9 },
        }) do
            local a, b = circle_both({ c[1], 0, c[2] }, 0.5, TALL)
            assert_same(a, b)
        end
    end)

    it("TB3. a circle inside the box but off the polygon's corner: the full test still decides", function()
        -- near the corner (2, 1): inside the box test, outside the corner radius
        local on, off = circle_both({ 1.7, 0, 1.3 }, 0.4, TALL)
        assert_same(on, off)
        assert.is_false(on[1])
    end)

    it("TB4. a segment ENDING on the box edge (max_x == min_x) reaches the full test", function()
        local on, off = seg_both({ 0, 0, 0 }, { 2, 0, 0 }, TALL)
        assert_same(on, off)
        local on2, off2 = seg_both({ 0, 0, 0 }, { 2 - 1e-9, 0, 0 }, TALL)
        assert_same(on2, off2)
        assert.is_false(on2[1])
        local on3, off3 = seg_both({ 0, 0, 0 }, { 6, 0, 0 }, TALL)
        assert_same(on3, off3)
        assert.is_true(on3[1])
        -- along the top edge (z == max_z) and a hair above it
        for _, z in ipairs({ 1, 1 + 1e-9 }) do
            local a, b = seg_both({ 0, 0, z }, { 6, 0, z }, TALL)
            assert_same(a, b)
        end
    end)

    it("TB5. a segment starting inside the region (the leave exemption) is unchanged", function()
        local on, off = seg_both({ 3, 0, 0 }, { 10, 0, 0 }, TALL)
        assert_same(on, off)
        assert.is_false(on[1])
    end)

    it("TB6. a non-number coordinate turns the segment reject off (the full test answers, as before)", function()
        local ok_on, err_on = pcall(function()
            Terrain.BROAD_PHASE = true
            return Terrain.segment_blocked_by_region({ "1", 0, "0" }, { 50, 0, 50 }, TALL)
        end)
        local ok_off, err_off = pcall(function()
            Terrain.BROAD_PHASE = false
            return Terrain.segment_blocked_by_region({ "1", 0, "0" }, { 50, 0, 50 }, TALL)
        end)
        Terrain.BROAD_PHASE = true
        assert.are.equal(ok_off, ok_on)
        assert.are.equal(tostring(err_off), tostring(err_on))
    end)

    it("TB7. a band whose edge GRAZES the region (distance == r) is the same both ways", function()
        -- the line z = -1.5 runs 0.5 below the bottom edge z = -1
        for _, z in ipairs({ -1.5, -1.5 - 1e-9, -1.5 + 1e-9 }) do
            local on, off = band_both({ 0, 0, z }, { 6, 0, z }, 0.5, ANY)
            assert_same(on, off)
        end
        local on = band_both({ 0, 0, -1.5 }, { 6, 0, -1.5 }, 0.5, ANY)
        assert.is_true(on[1])
        assert.is_true(rawequal(rock, on[2]))
    end)

    it("TB8. a region footprint REPLACED after it was read: the new footprint (and box) is used", function()
        assert.is_true((Terrain.circle_overlaps_region({ 3, 0, 0 }, 0.1, TALL)))
        local region = rock.regions[1]
        local moved = { { 10, -1 }, { 12, -1 }, { 12, 1 }, { 10, 1 } }
        region.polygon = moved
        region.footprint = Geometry.make_footprint({ moved }, { 11, 0 }, 0)
        local on, off = circle_both({ 3, 0, 0 }, 0.1, TALL)
        assert_same(on, off)
        assert.is_false(on[1])
        local on2, off2 = circle_both({ 11, 0, 0 }, 0.1, TALL)
        assert_same(on2, off2)
        assert.is_true(on2[1])
    end)

    it("TB9. a polygon edited with its footprint cleared is rebuilt; a footprint with no bounds is rebuilt", function()
        local region = rock.regions[1]
        region.polygon = { { 10, -1 }, { 12, -1 }, { 12, 1 }, { 10, 1 } }
        region.footprint = nil
        local on, off = seg_both({ 9, 0, 0 }, { 13, 0, 0 }, TALL)
        assert_same(on, off)
        assert.is_true(on[1])
        region.footprint = { polygons = { region.polygon } } -- no bounds
        local on2, off2 = band_both({ 9, 0, 3 }, { 13, 0, 3 }, 2, ANY)
        assert_same(on2, off2)
        assert.is_true(on2[1])
        assert.is_table(region.footprint.bounds)
    end)

    it("TB10. a region whose polygon has fewer than 3 vertices is skipped even with a stale footprint", function()
        local region = rock.regions[1]
        assert.is_table(Terrain._ensure_region_footprint(region))
        region.polygon = { { 2, -1 }, { 4, 1 } }
        local on, off = circle_both({ 3, 0, 0 }, 0.1, TALL)
        assert_same(on, off)
        assert.is_false(on[1])
        local s_on, s_off = seg_both({ 0, 0, 0 }, { 6, 0, 0 }, TALL)
        assert_same(s_on, s_off)
        local b_on, b_off = band_both({ 0, 0, 0 }, { 6, 0, 0 }, 0.5, ANY)
        assert_same(b_on, b_off)
    end)

    it("TB11. a REPLACED _ensure_region_footprint is called for every region, as before", function()
        local calls = 0
        local stock = Terrain._ensure_region_footprint
        Terrain._ensure_region_footprint = function(region)
            calls = calls + 1
            return stock(region)
        end
        Terrain.circle_overlaps_region({ 50, 0, 50 }, 0.5, ANY)
        assert.are.equal(2, calls)
        Terrain.segment_blocked_by_region({ 50, 0, 50 }, { 51, 0, 51 }, ANY)
        assert.are.equal(4, calls)
        Terrain.band_blocked_by_region({ 50, 0, 50 }, { 51, 0, 51 }, 0.5, ANY)
        assert.are.equal(6, calls)
        assert.is_false(Terrain._ensure_memo_inline())
    end)

    it("TB12. switch off = the old path, over a grid of probes", function()
        for x = -1, 7, 0.5 do
            for z = -3, 3, 0.5 do
                assert_same(circle_both({ x, 0, z }, 0.75, ANY))
                assert_same(seg_both({ x, 0, z }, { 3, 0, 5 }, ANY))
                assert_same(band_both({ x, 0, z }, { 6 - x, 0, -z }, 0.75, ANY))
            end
        end
    end)
end)

-- ========================================================================
-- SH / SM. The path search: hoisted models, per-call memo
-- ========================================================================

local function unit(id, owner, pos, radius)
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = "Knight of Astaris",
        position = pos,
        guid = "standee_" .. id,
        stats = { acc = 3, def = 12, spd = 6, rng = 0, pow = "3/1", hp = 6 },
        base_radius = radius or 0.5,
    })
end

local function search_all_ways(uid, dest, opts)
    local results = {}
    for _, hoist in ipairs({ true, false }) do
        for _, memo in ipairs({ true, false }) do
            for _, broad in ipairs({ true, false }) do
                Movement.SEARCH_HOIST, Movement.SEARCH_MEMO, Terrain.BROAD_PHASE = hoist, memo, broad
                local res, why = Movement.find_move_path(uid, dest, opts)
                table.insert(results, { res = res, why = why, stats = Movement._last_path_stats })
            end
        end
    end
    Movement.SEARCH_HOIST, Movement.SEARCH_MEMO, Terrain.BROAD_PHASE = true, true, true
    for i = 2, #results do
        assert.is_true(deep_equal(results[1], results[i]), "search variant " .. i .. " matches the optimised one")
    end
    return results[1]
end

describe("S101 SH/SM: the path search", function()
    before_each(function()
        State.terrain_pieces = {}
    end)

    it("SH1. round a model, a husk and a tall rock: every switch combination gives the same path", function()
        unit("A", "player1", { 0, 1, 0 })
        unit("B", "player2", { 2, 1, 0.2 })
        State.husks = { h1 = { position = { 3.5, 1, -1.2 } } }
        region_piece("rock", 5, -0.5, 6, 0.5)
        local r = search_all_ways("A", { 8, 1, 0 }, { max_inches = 12 })
        assert.is_table(r.res, tostring(r.why))
        assert.is_true(#r.res.path >= 3, "a curved witness")
    end)

    it("SH2. a hazard piece (two passes), an exclusion set and a node cap give the same answers", function()
        unit("A", "player1", { 0, 1, 0 })
        unit("B", "player2", { 2, 1, 0 })
        unit("C", "player2", { 2, 1, 1.4 })
        local hz = region_piece("hz", 2.6, -2, 3.4, -0.6)
        hz.regions = {}
        hz.skills = { { name = "Hazardous", level = 2 } }
        search_all_ways("A", { 5, 1, 0 }, { max_inches = 9 })
        search_all_ways("A", { 5, 1, 0 }, { max_inches = 9, exclude = { C = true } })
        search_all_ways("A", { 5, 1, 0 }, { max_inches = 9, node_cap = 5 })
        search_all_ways("A", { 5, 1, 0 }, { max_inches = 3 })
    end)

    it("SH3. a destination on a model is refused the same way (destination blocked)", function()
        unit("A", "player1", { 0, 1, 0 })
        unit("B", "player2", { 3, 1, 0 })
        unit("W", "player2", { 1.5, 1, 0 })
        local r = search_all_ways("A", { 3.2, 1, 0 }, { max_inches = 8 })
        assert.is_nil(r.res)
        assert.are.equal("destination blocked", r.why)
    end)

    it("SH4. a REPLACED position_blocked_by_model is honoured (the hoist steps aside)", function()
        unit("A", "player1", { 0, 1, 0 })
        unit("B", "player2", { 2, 1, 0 })
        assert.is_true(Movement._search_hoist_ok())
        Movement.position_blocked_by_model = function()
            return true, "everything"
        end
        assert.is_false(Movement._search_hoist_ok())
        local res, why = Movement.find_move_path("A", { 4, 1, 0 }, { max_inches = 8 })
        assert.is_nil(res)
        assert.are.equal("destination blocked", why)
    end)

    it("SH5. the board changes BETWEEN two searches: the second one sees it (nothing outlives a call)", function()
        unit("A", "player1", { 0, 1, 0 })
        unit("B", "player2", { 2, 1, 0 })
        local first = search_all_ways("A", { 4, 1, 0 }, { max_inches = 8 })
        assert.is_true(#first.res.path >= 3, "curves round B")
        State.units.B.position = { 2, 1, 5 } -- B walks off the line
        local second = search_all_ways("A", { 4, 1, 0 }, { max_inches = 8 })
        assert.are.equal(2, #second.res.path, "the chord is clear now")
        State.units.B.position = { 2, 1, 0 }
        State.units.B = nil -- B dies
        local third = search_all_ways("A", { 4, 1, 0 }, { max_inches = 8 })
        assert.are.equal(2, #third.res.path)
        region_piece("wall", 1.5, -0.5, 2.5, 0.5) -- terrain placed
        local fourth = search_all_ways("A", { 4, 1, 0 }, { max_inches = 8 })
        assert.is_true(#fourth.res.path >= 3, "curves round the new wall")
    end)

    it("SH6. the hoisted predicates answer exactly what the per-call ones answer over a probe grid", function()
        unit("A", "player1", { 0, 1, 0 })
        unit("B", "player2", { 2, 1, 0.3 }, 0.9)
        State.husks = { h1 = { position = { 3.5, 1, -1.2 } }, h2 = { guid = "", position = { 1, 1, 2 } } }
        region_piece("rock", 4, -0.5, 5, 0.5)
        region_piece("low", -2, 2, -1, 3, "short")
        local ex = { A = true }
        Movement.SEARCH_HOIST = true
        local seg_on, wp_on = Movement._find_path_predicates(0.5, "standee_A", ex)
        Movement.SEARCH_HOIST = false
        local seg_off, wp_off = Movement._find_path_predicates(0.5, "standee_A", ex)
        Movement.SEARCH_HOIST = true
        local n = 0
        for x = -2, 6, 0.5 do
            for z = -2, 3, 0.5 do
                local p = { x, 1, z }
                assert.are.equal(wp_off(p), wp_on(p), "waypoint " .. x .. "," .. z)
                assert.are.equal(seg_off({ 0, 1, 0 }, p), seg_on({ 0, 1, 0 }, p), "segment to " .. x .. "," .. z)
                assert.are.equal(seg_off(p, { 0, 1, 0.0004 }), seg_on(p, { 0, 1, 0.0004 }))
                n = n + 1
            end
        end
        assert.is_true(n > 100)
    end)

    -- The hoist must not read a radius the old sweeps would not have read in
    -- the same call: live, Movement.base_radius_of reaches
    -- Bridge.get_base_radius, which caches a standee's bounds PERMANENTLY.
    -- The first read of each model must come at the same moment, in the
    -- same order, with the hoist on and off.
    local function first_radius_reads(hoist, memo, uid, dest, opts)
        Movement.SEARCH_HOIST, Movement.SEARCH_MEMO = hoist, memo
        local stock = Movement.base_radius_of
        local seen, order = {}, {}
        Movement.base_radius_of = function(entity, headless_default)
            local key = type(entity) == "table" and (entity.guid or entity.unit_id or "?") or tostring(entity)
            if not seen[key] then
                seen[key] = true
                table.insert(order, key)
            end
            return stock(entity, headless_default)
        end
        local ok, res, why = pcall(Movement.find_move_path, uid, dest, opts)
        Movement.base_radius_of = stock
        Movement.SEARCH_HOIST, Movement.SEARCH_MEMO = true, true
        assert.is_true(ok, tostring(res))
        return order, res, why, seen
    end

    it("SH7. the hoist reads each model's radius LAZILY: the same first reads, in order, as the old sweeps", function()
        unit("A", "player1", { 0, 1, 0 })
        unit("W", "player2", { 2, 1, 0 }) -- on the chord AND under the destination
        unit("F1", "player2", { -4, 1, 4 })
        unit("F2", "player1", { 6, 1, -5 })
        unit("F3", "player2", { -3, 1, -6 })
        -- a husk with a standee: every model sweep visits the units first,
        -- and a unit (W) blocks every sweep this search makes, so the old
        -- code never reaches the husk -- an eager build would read it.
        State.husks = { h1 = { guid = "husk_g", base_radius = 0.6, position = { 9, 1, 9 } } }
        for _, memo in ipairs({ true, false }) do
            local on, res_on, why_on, seen_on = first_radius_reads(true, memo, "A", { 2.2, 1, 0 }, { max_inches = 8 })
            local off, res_off, why_off = first_radius_reads(false, memo, "A", { 2.2, 1, 0 }, { max_inches = 8 })
            assert.are.equal("destination blocked", why_off)
            assert.are.equal(why_off, why_on)
            assert.are.equal(res_off, res_on)
            assert.are.same(off, on, "first radius reads, memo " .. tostring(memo))
            assert.is_nil(seen_on["husk_g"], "the old code stops at W and never reads the husk")
        end
        -- a search that runs to a curved witness reads the same models, in the same order
        local dest = { 4, 1, 0 }
        State.units.W.position = { 2, 1, 0.2 }
        local on, res_on = first_radius_reads(true, true, "A", dest, { max_inches = 8 })
        local off, res_off = first_radius_reads(false, false, "A", dest, { max_inches = 8 })
        assert.is_table(res_off)
        assert.is_true(deep_equal(res_off, res_on))
        assert.are.same(off, on)
    end)

    it("SM1. the memo asks the inner predicate ONCE per distinct question", function()
        local seg_calls, wp_calls = 0, 0
        local seg, wp = Movement._memo_predicates(function(a, b)
            seg_calls = seg_calls + 1
            return a[1] < b[1]
        end, function(p)
            wp_calls = wp_calls + 1
            return p[3] > 0
        end)
        assert.is_true(seg({ 0, 1, 0 }, { 1, 1, 0 }))
        assert.is_true(seg({ 0, 9, 0 }, { 1, 7, 0 })) -- y is never read: the same question
        assert.is_false(seg({ 1, 1, 0 }, { 0, 1, 0 }))
        assert.are.equal(2, seg_calls)
        assert.is_true(wp({ 0, 1, 1 }))
        assert.is_true(wp({ 0, 1, 1 }))
        assert.is_false(wp({ 0, 1, -1 }))
        assert.are.equal(2, wp_calls)
    end)

    it("SM2. -0 and +0 are different memo keys; NaN and keyed positions bypass the memo", function()
        assert.are.equal("-0", Movement._memo_coord(-0.0))
        assert.are.equal(0, Movement._memo_coord(0.0))
        assert.are.equal(2.5, Movement._memo_coord(2.5))
        local calls = 0
        local _, wp = Movement._memo_predicates(function()
            return true
        end, function(p)
            calls = calls + 1
            return 1 / (p.x or p[1]) > 0 -- the readers take .x first, as _get_xz does
        end)
        assert.is_true(wp({ 0.0, 1, 0 }))
        assert.is_false(wp({ -0.0, 1, 0 }), "-0 is not handed +0's answer")
        assert.are.equal(2, calls)
        local nan = 0 / 0
        wp({ nan, 1, 0 })
        wp({ nan, 1, 0 })
        assert.are.equal(4, calls, "NaN is never a key")
        wp({ x = 1, y = 1, z = 0 })
        wp({ x = 1, y = 1, z = 0 })
        assert.are.equal(6, calls, "a keyed position is judged afresh")
        -- a position with BOTH shapes: the readers take .x, so it must not
        -- share the array key [1]
        assert.is_true(wp({ -5, 1, 0, x = 1, z = 0 }))
        assert.is_false(wp({ -5, 1, 0, x = -1, z = 0 }))
        assert.are.equal(8, calls)
    end)

    it("SM3. switch off = the old path: no memo between the questions", function()
        Movement.SEARCH_MEMO = false
        unit("A", "player1", { 0, 1, 0 })
        unit("B", "player2", { 2, 1, 0 })
        local inner = 0
        local stock = Movement._memo_predicates
        Movement._memo_predicates = function(...)
            inner = inner + 1
            return stock(...)
        end
        Movement.find_move_path("A", { 4, 1, 0 }, { max_inches = 8 })
        Movement._memo_predicates = stock
        assert.are.equal(0, inner)
    end)
end)

-- ========================================================================
-- LI. The LoS model sweep without closures
-- ========================================================================

describe("S101 LI: Movement.LOS_INLINE", function()
    before_each(function()
        State.terrain_pieces = {}
    end)

    local function los_both(...)
        local args = table.pack(...)
        return both_ways(Movement, "LOS_INLINE", function()
            return Movement.has_los(table.unpack(args, 1, args.n))
        end)
    end

    it(
        "LI1. units, husks (standee and guid-less), exclusions and Pinpoint: the same result, blockers in order",
        function()
            unit("S", "player1", { 0, 1, 0 })
            unit("T", "player2", { 8, 1, 0 })
            unit("M1", "player2", { 3, 1, 0.4 })
            unit("M2", "player1", { 5, 1, -0.6 }, 1.1)
            State.husks = {
                -- an explicit radius: blocks at 1.2", would not at the logical 0.4"
                h1 = { guid = "husk_g", base_radius = 1.2, position = { 6, 1, 0.8 } },
                h2 = { guid = "", position = { 2, 1, -0.2 } },
            }
            local cases = {
                { { 0, 1, 0 }, { 8, 1, 0 }, { "standee_S", "standee_T" } },
                { { 0, 1, 0 }, { 8, 1, 0 }, { "S", "T", "M1" } },
                { { 0, 1, 0 }, { 8, 1, 0 }, { "standee_S" }, { ignore_units = true } },
                { { 0, 1, 0 }, { 0, 1, 0 }, nil },
                { { x = 0, y = 1, z = 0 }, { x = 8, y = 1, z = 3 }, nil },
                { { 3, 1, 0.4 }, { 8, 1, 0 }, nil }, -- origin inside M1's disc
            }
            for i, c in ipairs(cases) do
                local on, off = los_both(c[1], c[2], c[3], c[4])
                assert.is_true(deep_equal(on[1], off[1]), "case " .. i)
            end
            local on = los_both({ 0, 1, 0 }, { 8, 1, 0 }, { "standee_S", "standee_T" })
            assert.is_false(on[1].clear)
            assert.is_true(#on[1].blockers >= 3)
            local husk_seen = false
            for _, b in ipairs(on[1].blockers) do
                husk_seen = husk_seen or b.id == "h1"
            end
            assert.is_true(husk_seen, "the 1.2-inch husk blocks")
        end
    )

    it("LI2. a grid of rim samples: has_los_to_base reads the same both ways", function()
        unit("S", "player1", { 0, 1, 0 })
        unit("T", "player2", { 7, 1, 1 })
        unit("M", "player2", { 3.5, 1, 0.5 }, 1.0)
        for x = 5, 9, 0.5 do
            for z = -2, 3, 0.5 do
                local on, off = both_ways(Movement, "LOS_INLINE", function()
                    return Movement.has_los_to_base({ 0, 1, 0 }, { x, 1, z }, 0.75, { "standee_S" })
                end)
                assert.is_true(deep_equal(on[1], off[1]), x .. "," .. z)
            end
        end
    end)
end)
