-- S101b: the engine's PURE speedups, second pass. Each has a switch that
-- defaults ON and keeps the old path callable; every example compares the two.
--
--   QM  Movement.QUERY_MEMO -- inside one Bot.unit_order call a unit's attack
--       list (Phases._get_valid_attack_targets) and a (unit, enemy) charge
--       gate (Movement.validate_charge) are computed once; every read first
--       checks the engaged pairs read as they did when the answer was made.
--   LH  Movement.LOS_BASE_HOIST -- has_los_to_base reads the models once for
--       the centre line and its 32 rim samples.
--   EP  Terrain.EDGE_PRUNE -- the capsule's edge walk (band, Hazardous
--       entering) skips the edges that cannot decide `<= r_sq`.
--   MD  Geometry.MIN_DIST_PRUNE -- polygon_min_distance skips the edge pairs
--       that cannot lower the running minimum.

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

local SWITCHES = {
    { Movement, "QUERY_MEMO" },
    { Movement, "LOS_BASE_HOIST" },
    { Terrain, "EDGE_PRUNE" },
    { Geometry, "MIN_DIST_PRUNE" },
}

local saved = {}
local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end
-- undo the most recent stub
local function pop_stub()
    saved[#saved].tbl[saved[#saved].key] = saved[#saved].val
    table.remove(saved)
end

before_each(function()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Terrain.reset()
    Bridge._base_radius_cache = {}
    State.current_phase = "action"
    State.round = 2
    State.initiative = "player2"
    State.active_player = "player2"
    State.bot_players = {}
    State.husks = {}
    State.terrain_pieces = {}
    Bot.stop()
    Bot.eval_reset()
    Bot._levels = {}
    Movement.query_memo_close()
    for _, s in ipairs(SWITCHES) do
        s[1][s[2]] = true
    end
    stub(_G, "printToAll", function() end)
end)

after_each(function()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    for _, s in ipairs(SWITCHES) do
        s[1][s[2]] = true
    end
    Movement.query_memo_close()
    Bot.stop()
    Bot._levels = {}
    State.bot_players = {}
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

local function card_unit(id, owner, pos, card_name, opts)
    opts = opts or {}
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = card_name,
        position = pos,
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        health = opts.health or stats.hp,
        base_radius = opts.radius,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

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

local function region_piece(guid, x0, z0, x1, z1, kind, poly)
    poly = poly or { { x0, z0 }, { x1, z0 }, { x1, z1 }, { x0, z1 } }
    local entry = {
        guid = guid,
        card_name = "Rock " .. guid,
        position = { (x0 + x1) / 2, 0, (z0 + z1) / 2 },
        footprint = Geometry.make_footprint({ poly }, { (x0 + x1) / 2, (z0 + z1) / 2 }, 0),
        regions = { { kind = kind or "tall", polygon = poly } },
        skills = {},
    }
    table.insert(State.terrain_pieces, entry)
    return entry
end

-- A deterministic LCG (never math.random: the engine's RNG stays untouched).
local function lcg(seed)
    local s = seed
    return function()
        s = (s * 1103515245 + 12345) % 2147483648
        return s / 2147483648
    end
end

-- ========================================================================
-- QM. The query memo
-- ========================================================================

-- A board with charges and shots to ask about: two p2 units, three p1
-- targets, one of them screened by a tall wall.
local function charge_board()
    card_unit("a", "player2", { 0, 1, 0 }, "Boneclaw Raider")
    card_unit("b", "player2", { 0, 1, 6 }, "Citadel Crossbowman")
    card_unit("x", "player1", { 6, 1, 0 }, "Cabra Mauler")
    card_unit("y", "player1", { 4, 1, 6 }, "Knight of Astaris")
    card_unit("z", "player1", { -6, 1, 3 }, "Cursehost Boar")
    region_piece("wall", -3.5, 1, -3, 4)
    Engagement.update()
end

local function count_calls(tbl, key)
    local n = { 0 }
    local f = tbl[key]
    stub(tbl, key, function(...)
        n[1] = n[1] + 1
        return f(...)
    end)
    return n
end

describe("S101b QM: Movement.QUERY_MEMO", function()
    it("QM1. inside an open memo each (unit, target) gate is computed once; answers are copies", function()
        charge_board()
        local raw = count_calls(Movement, "_validate_charge_raw")
        assert.is_true(Movement.query_memo_open())
        local first = Movement.validate_charge("a", "x")
        local second = Movement.validate_charge("a", "x")
        assert.are.equal(1, raw[1])
        assert.is_true(deep_equal(first, second))
        assert.is_false(rawequal(first, second))
        second.valid = "scribbled"
        second.reason = "scribbled"
        local third = Movement.validate_charge("a", "x")
        assert.is_true(deep_equal(first, third), "a caller's mutation never reaches the memo")
        Movement.validate_charge("a", "y")
        Movement.validate_charge("b", "x")
        assert.are.equal(3, raw[1], "the key is the pair")
        Movement.query_memo_close()
        Movement.validate_charge("a", "x")
        assert.are.equal(4, raw[1], "closed: computed again")
    end)

    it("QM2. switch off = the old path: the memo never opens, every call computes", function()
        charge_board()
        Movement.QUERY_MEMO = false
        assert.is_false(Movement.query_memo_open())
        assert.is_nil(Movement._query_memo)
        local raw = count_calls(Movement, "_validate_charge_raw")
        local traw = count_calls(Phases, "_get_valid_attack_targets_raw")
        Movement.validate_charge("a", "x")
        Movement.validate_charge("a", "x")
        Phases._get_valid_attack_targets("b")
        Phases._get_valid_attack_targets("b")
        assert.are.equal(2, raw[1])
        assert.are.equal(2, traw[1])
        -- and an open memo is ignored while the switch is off
        Movement.QUERY_MEMO = true
        assert.is_true(Movement.query_memo_open())
        Movement.QUERY_MEMO = false
        Movement.validate_charge("a", "x")
        Movement.validate_charge("a", "x")
        assert.are.equal(4, raw[1])
    end)

    it("QM3. the engaged pairs changing between two asks drops the answers (Engagement.update)", function()
        card_unit("a", "player2", { 0, 1, 0 }, "Boneclaw Raider")
        card_unit("x", "player1", { 2.2, 1, 0 }, "Cabra Mauler")
        Engagement._engaged_pairs = {} -- stale: the two are within 1"
        Movement.query_memo_open()
        local before = Movement.validate_charge("a", "x")
        Movement.QUERY_MEMO = false
        local fresh_before = Movement.validate_charge("a", "x")
        Movement.QUERY_MEMO = true
        assert.is_true(deep_equal(fresh_before, before))
        Engagement.update() -- now engaged (Phases._charge_landing does this)
        local after = Movement.validate_charge("a", "x")
        assert.are.equal("already engaged with target", after.reason)
        assert.are.equal(1, Movement._query_memo.flushes)
        -- the reverse: pairs emptied again
        Engagement._engaged_pairs = {}
        local again = Movement.validate_charge("a", "x")
        assert.is_true(deep_equal(before, again))
    end)

    it("QM4. a pair written IN PLACE (same table) is seen; a pair's ids rewritten in place too", function()
        card_unit("a", "player2", { 0, 1, 0 }, "Boneclaw Raider")
        card_unit("x", "player1", { 2.2, 1, 0 }, "Cabra Mauler")
        card_unit("w", "player1", { 0, 1, 9 }, "Cabra Mauler")
        Engagement._engaged_pairs = {}
        Movement.query_memo_open()
        local before = Movement.validate_charge("a", "x")
        assert.is_not.equal("already engaged with target", before.reason)
        Engagement._engaged_pairs["a|x"] = { "a", "x" }
        local after = Movement.validate_charge("a", "x")
        assert.are.equal("already engaged with target", after.reason)
        -- same key, different ids in the pair (a reader of pair[1]/[2] would see it)
        Engagement._engaged_pairs["a|x"][2] = "w"
        Movement.validate_charge("a", "x")
        assert.are.equal(2, Movement._query_memo.flushes)
        -- a pair that is not a table: the memo never trusts the set
        Engagement._engaged_pairs["junk"] = true
        local raw = count_calls(Movement, "_validate_charge_raw")
        Movement.validate_charge("a", "x")
        Movement.validate_charge("a", "x")
        assert.are.equal(2, raw[1])
        Engagement._engaged_pairs = "not a table"
        Movement.validate_charge("a", "x")
        Movement.validate_charge("a", "x")
        assert.are.equal(4, raw[1])
    end)

    it("QM5. pair-set boundaries: one added, one removed, one swapped for another of the same size", function()
        charge_board()
        Engagement._engaged_pairs = { ["a|x"] = { "a", "x" } }
        Movement.query_memo_open()
        local raw = count_calls(Movement, "_validate_charge_raw")
        Movement.validate_charge("a", "y")
        Movement.validate_charge("a", "y")
        assert.are.equal(1, raw[1])
        Engagement._engaged_pairs = { ["a|x"] = { "a", "x" } } -- a NEW table, same content: kept
        Movement.validate_charge("a", "y")
        assert.are.equal(1, raw[1])
        Engagement._engaged_pairs["b|y"] = { "b", "y" } -- added
        Movement.validate_charge("a", "y")
        assert.are.equal(2, raw[1])
        Engagement._engaged_pairs["b|y"] = nil -- removed
        Movement.validate_charge("a", "y")
        assert.are.equal(3, raw[1])
        Engagement._engaged_pairs = { ["b|z"] = { "b", "z" } } -- swapped, same count
        Movement.validate_charge("a", "y")
        assert.are.equal(4, raw[1])
    end)

    it("QM6. _get_valid_attack_targets: once per unit, the same list in the same order, fresh copies", function()
        charge_board()
        local traw = count_calls(Phases, "_get_valid_attack_targets_raw")
        local off = Phases._get_valid_attack_targets("b")
        assert.is_true(#off > 0, "fixture: the crossbow has a shot")
        Movement.query_memo_open()
        local m1 = Phases._get_valid_attack_targets("b")
        local m2 = Phases._get_valid_attack_targets("b")
        assert.are.equal(2, traw[1])
        assert.is_true(deep_equal(off, m1))
        assert.is_true(deep_equal(m1, m2))
        assert.is_false(rawequal(m1, m2))
        assert.is_false(rawequal(m1[1], m2[1]))
        m2[1].unit_id = "scribbled"
        table.insert(m2, { unit_id = "junk" })
        assert.is_true(deep_equal(off, Phases._get_valid_attack_targets("b")))
        Engagement._engaged_pairs["b|y"] = { "b", "y" }
        Phases._get_valid_attack_targets("b")
        assert.are.equal(3, traw[1], "a pair change drops the lists too")
        -- a non-string id bypasses the memo
        Phases._get_valid_attack_targets(nil)
        Phases._get_valid_attack_targets(nil)
        assert.are.equal(5, traw[1])
    end)

    it("QM7. a throwing gate is never memoised: the next ask computes (and throws) again", function()
        charge_board()
        Movement.query_memo_open()
        local calls = 0
        stub(Movement, "_validate_charge_raw", function()
            calls = calls + 1
            error("boom")
        end)
        assert.has_error(function()
            Movement.validate_charge("a", "x")
        end)
        assert.has_error(function()
            Movement.validate_charge("a", "x")
        end)
        assert.are.equal(2, calls)
    end)

    it("QM7b. an answer computed while the engaged pairs changed is never served (gate and list)", function()
        charge_board()
        Engagement._engaged_pairs = {}
        Movement.query_memo_open()
        local n = 0
        stub(Movement, "_validate_charge_raw", function()
            n = n + 1
            if n == 1 then
                Engagement._engaged_pairs = { ["a|x"] = { "a", "x" } } -- written mid-call
            end
            return { valid = true, n = n }
        end)
        assert.are.equal(1, Movement.validate_charge("a", "x").n)
        assert.are.equal(2, Movement.validate_charge("a", "x").n, "the mid-call answer is not served")
        assert.are.equal(2, Movement.validate_charge("a", "x").n, "the next one is")
        local m = 0
        stub(Phases, "_get_valid_attack_targets_raw", function()
            m = m + 1
            if m == 1 then
                Engagement._engaged_pairs = {}
            end
            return { { unit_id = "t" .. m } }
        end)
        assert.are.equal("t1", Phases._get_valid_attack_targets("b")[1].unit_id)
        assert.are.equal("t2", Phases._get_valid_attack_targets("b")[1].unit_id)
        assert.are.equal("t2", Phases._get_valid_attack_targets("b")[1].unit_id)
        -- and a memo closed (or replaced) mid-call keeps nothing in the new one
        local k = 0
        stub(Movement, "_validate_charge_raw", function()
            k = k + 1
            if k == 1 then
                Movement.query_memo_close()
                Movement.query_memo_open()
            end
            return { valid = false, k = k }
        end)
        assert.are.equal(1, Movement.validate_charge("b", "y").k)
        assert.are.equal(2, Movement.validate_charge("b", "y").k)
    end)

    it("QM8. a nested open is refused; only the opener closes; H.reset closes a leftover", function()
        assert.is_true(Movement.query_memo_open())
        local memo = Movement._query_memo
        assert.is_false(Movement.query_memo_open())
        assert.is_true(rawequal(memo, Movement._query_memo))
        Bot._H.reset()
        assert.is_nil(Movement._query_memo, "no memo survives into a tick")
    end)

    it("QM9. Bot.unit_order: closed after it returns AND after it throws (the same error)", function()
        charge_board()
        Bot.set_level("player2", "hard")
        State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
        local seen_open = false
        local stock = Movement.validate_charge
        stub(Movement, "validate_charge", function(...)
            seen_open = seen_open or Movement._query_memo ~= nil
            return stock(...)
        end)
        Bot.unit_order("player2")
        assert.is_true(seen_open, "the order ran with a memo open")
        assert.is_nil(Movement._query_memo)
        stub(Bot, "_unit_order_raw", function()
            error("order boom", 0)
        end)
        local ok, err = pcall(Bot.unit_order, "player2")
        assert.is_false(ok)
        assert.are.equal("order boom", err)
        assert.is_nil(Movement._query_memo)
        -- a memo left open (an escaped CLR exception) never feeds an order:
        -- the order drops it, works with its own and closes that
        saved[#saved].tbl[saved[#saved].key] = saved[#saved].val
        table.remove(saved)
        Movement.query_memo_open()
        local leftover = Movement._query_memo
        leftover.vc.a = { x = { valid = "stale" } }
        local seen = {}
        local inner = Movement.validate_charge
        stub(Movement, "validate_charge", function(u, t)
            if Movement._query_memo then
                table.insert(seen, Movement._query_memo)
            end
            return inner(u, t)
        end)
        Bot.unit_order("player2")
        assert.is_true(#seen > 0)
        for _, m in ipairs(seen) do
            assert.is_false(rawequal(leftover, m), "the leftover memo is never read")
        end
        assert.is_nil(Movement._query_memo)
    end)

    -- The order lists of every level, memo on and off, on boards that reach
    -- the charge door (can_charge_any: the door's Engagement.update between
    -- the two gate reads) and Hard's second validate_charge sweep.
    local function orders(level, setup)
        local lists = {}
        for _, on in ipairs({ true, false }) do
            State.init()
            Engagement.reset()
            EffectRegistry.reset()
            State.terrain_pieces = {}
            State.husks = {}
            State.current_phase = "action"
            State.round = 2
            State.initiative = "player2"
            State.active_player = "player2"
            Bot.eval_reset()
            Bot._levels = {}
            setup()
            State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
            Bot.set_level("player2", level)
            Movement.QUERY_MEMO = on
            lists[#lists + 1] = Bot.unit_order("player2")
        end
        Movement.QUERY_MEMO = true
        return lists[1], lists[2]
    end

    for _, level in ipairs({ "easy", "normal", "hard" }) do
        it("QM10. " .. level .. ": Bot.unit_order is the same list, order included, memo on and off", function()
            local boards = {
                charge_board,
                function()
                    charge_board()
                    Engagement._engaged_pairs = {} -- stale at the start: the door refreshes it
                    card_unit("c", "player2", { 5.5, 1, 1.4 }, "Cabra Mauler") -- within 1" of x
                end,
                function()
                    -- a wide board: many enemies within 2 x SPD, some screened
                    card_unit("a", "player2", { 0, 1, 0 }, "Boneclaw Raider")
                    card_unit("b", "player2", { 2, 1, -3 }, "Knight of Astaris")
                    card_unit("c", "player2", { -2, 1, -3 }, "Cabra Mauler")
                    card_unit("x", "player1", { 0, 1, 9 }, "Cabra Mauler", { health = 3 })
                    card_unit("y", "player1", { 5, 1, 7 }, "Knight of Astaris")
                    card_unit("z", "player1", { -5, 1, 8 }, "Cursehost Boar")
                    card_unit("w", "player1", { 0, 1, 4.5 }, "Citadel Crossbowman")
                    region_piece("wall", 1, 3, 3, 3.6)
                    State.husks.h1 = { guid = "husk_g", position = { -3, 1, 5 }, active = true }
                    Engagement.update()
                end,
            }
            for i, b in ipairs(boards) do
                local on, off = orders(level, b)
                assert.are.same(off, on, level .. " board " .. i)
                assert.is_true(#on >= 2, "fixture: units to order")
            end
        end)
    end

    -- The memo's answer and a fresh computation of the same question, now.
    local function vc_fresh(u, t)
        Movement.QUERY_MEMO = false
        local r = Movement.validate_charge(u, t)
        Movement.QUERY_MEMO = true
        return r
    end
    local function vat_fresh(u)
        Movement.QUERY_MEMO = false
        local r = Phases._get_valid_attack_targets(u)
        Movement.QUERY_MEMO = true
        return r
    end

    -- An order that throws past its own close: in TTS a CLR exception (a
    -- stale-userdata NRE) aborts the script call through every pcall, so
    -- Bot.unit_order's close never runs. Modelled by a close that does nothing.
    local function leave_memo_open(body)
        Bot.set_level("player2", "normal")
        State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
        stub(Movement, "query_memo_close", function() end)
        stub(Bot, "_unit_order_raw", function()
            body()
            error("clr escape", 0)
        end)
        local ok, err = pcall(Bot.unit_order, "player2")
        pop_stub()
        pop_stub()
        assert.is_false(ok)
        assert.are.equal("clr escape", err)
        assert.is_not_nil(Movement._query_memo, "fixture: the memo was left open")
        return Movement._query_memo
    end

    it(
        "QM12. a memo LEFT OPEN by a throwing order: a position change, read from outside, is the fresh answer",
        function()
            charge_board()
            local before = nil
            leave_memo_open(function()
                before = Movement.validate_charge("a", "x")
                Phases._get_valid_attack_targets("b")
            end)
            assert.is_true(before.valid, "fixture: a can charge x")
            -- x walks out of charge range; nothing refreshes the engaged pairs
            -- (they read the same: neither was engaged), so only the board check
            -- can see it
            State.units.x.position = { 40, 1, 0 }
            local after = Movement.validate_charge("a", "x")
            assert.is_true(deep_equal(vc_fresh("a", "x"), after))
            assert.is_false(after.valid, "the move changed the answer")
            assert.is_true(Movement._query_memo == nil or (Movement._query_memo.flushes or 0) >= 1)
            -- the attack list too: the crossbow's target moved out of range
            local list_before = vat_fresh("b")
            State.units.y.position = { 4, 1, 40 }
            assert.is_true(deep_equal(vat_fresh("b"), Phases._get_valid_attack_targets("b")))
            assert.is_false(deep_equal(list_before, vat_fresh("b")), "fixture: the move changed the list")
        end
    )

    it("QM12b. a leftover memo: health / exhausted / owner / AP / activation / table changes each drop it", function()
        charge_board()
        State.current_activation = { unit_id = "a", ap = 2 }
        leave_memo_open(function()
            Movement.validate_charge("a", "x")
        end)
        local raw = count_calls(Movement, "_validate_charge_raw")
        Movement.validate_charge("a", "x")
        assert.are.equal(0, raw[1], "fixture: unchanged, the leftover answers")
        local changes = {
            function()
                State.units.x.health = State.units.x.health - 1
            end,
            function()
                State.units.a.exhausted = true
            end,
            function()
                State.units.y.owner = "player2"
            end,
            function()
                State.current_activation.ap = 1
            end,
            function()
                State.current_activation = { unit_id = "a", ap = 1 }
            end,
            function()
                State.current_activation.unit_id = "b"
            end,
            function()
                local copy = {}
                for k, v in pairs(State.units) do
                    copy[k] = v
                end
                State.units = copy
            end,
            function()
                State.husks.h9 = { guid = "", position = { 9, 1, 9 }, active = true }
            end,
            function()
                State.husks.h9.position = { 9, 1, 8 }
            end,
            function()
                State.units.z.position[1] = State.units.z.position[1] + 0.25 -- in place
            end,
        }
        local expect = 0
        for i, change in ipairs(changes) do
            change()
            local got = Movement.validate_charge("a", "x")
            expect = expect + 1
            assert.are.equal(expect, raw[1], "change " .. i .. " recomputes")
            local fresh = vc_fresh("a", "x")
            expect = expect + 1 -- (the fresh read's own computation)
            assert.is_true(deep_equal(fresh, got), "change " .. i)
            Movement.validate_charge("a", "x")
            assert.are.equal(expect, raw[1], "change " .. i .. ": then it answers from the memo again")
        end
    end)

    it("QM13. a memo from another TTS frame (Time.time) is closed on the spot; the same frame keeps it", function()
        charge_board()
        stub(Time, "time", 1.5)
        assert.is_true(Movement.query_memo_open())
        assert.are.equal(1.5, Movement._query_memo.frame)
        local raw = count_calls(Movement, "_validate_charge_raw")
        Movement.validate_charge("a", "x")
        Movement.validate_charge("a", "x")
        assert.are.equal(1, raw[1], "the same frame: memoised")
        stub(Time, "time", 1.5166)
        Movement.validate_charge("a", "x")
        assert.are.equal(2, raw[1], "the next frame: computed")
        assert.is_nil(Movement._query_memo, "and the leftover is closed")
        Movement.validate_charge("a", "x")
        assert.are.equal(3, raw[1])
        -- no clock (headless): nil == nil, the memo works
        stub(_G, "Time", nil)
        assert.is_nil(Movement._query_frame())
        assert.is_true(Movement.query_memo_open())
        Movement.validate_charge("a", "x")
        Movement.validate_charge("a", "x")
        assert.are.equal(4, raw[1])
        -- a clock that appears after the open (or a junk one) closes it
        stub(_G, "Time", { time = 0 / 0 })
        Movement.validate_charge("a", "x")
        assert.is_nil(Movement._query_memo)
    end)

    it("QM14. Bot.stop, Bot.start and Bot.set_seat close a leftover query memo (and the sample memo)", function()
        for _, f in ipairs({
            function()
                Bot.stop()
            end,
            function()
                Bot.start()
                Bot.stop()
            end,
            function()
                Bot.set_seat("player2", false)
            end,
            function()
                Bot.set_seat("player1", true)
                Bot.set_seat("player1", nil)
            end,
        }) do
            Movement.query_memo_open()
            Bot._sample_memo = {}
            assert.is_not_nil(Movement._query_memo)
            f()
            assert.is_nil(Movement._query_memo)
            assert.is_nil(Bot._sample_memo)
        end
        -- and Bot.start on its own (the loop is left running: stop it after)
        Movement.query_memo_open()
        Bot._sample_memo = {}
        stub(Bot, "_schedule", function() end)
        Bot.start()
        assert.is_nil(Movement._query_memo)
        assert.is_nil(Bot._sample_memo)
        Bot.stop()
    end)

    it(
        "QM15. a STALE pair set at the order's start (a unit removed without Engagement.update) and the door's refresh",
        function()
            -- combat.lua's force-clean and Decree remove a unit with no
            -- Engagement.update: its pair stays behind, so `a` still reads
            -- engaged (with a ghost) when the order starts; the charge door's
            -- Engagement.update drops the ghost mid-order. Every level, memo on
            -- and off from the SAME start, must give the same order -- and the
            -- memo must have flushed.
            for _, level in ipairs({ "easy", "normal", "hard" }) do
                local function setup()
                    charge_board()
                    card_unit("g", "player1", { 1.6, 1, 0.6 }, "Cabra Mauler") -- engaged with a
                    Engagement.update()
                    assert.is_true(Engagement.is_engaged("a"), "fixture: a engaged with g")
                    State.end_activation_if_active("g", State.units.g)
                    State.units.g = nil -- no Engagement.update: the ghost pair stays
                    assert.is_true(Engagement.is_engaged("a"), "fixture: stale")
                end
                local flushes = 0
                local close = Movement.query_memo_close
                stub(Movement, "query_memo_close", function()
                    local m = Movement._query_memo
                    flushes = flushes + (m and m.flushes or 0)
                    return close()
                end)
                local on, off = orders(level, setup)
                pop_stub()
                assert.are.same(off, on, level)
                assert.is_true(flushes > 0, level .. ": the door's refresh flushed the memo")
            end
        end
    )

    it("QM11. the FIRST calls of the Bridge readers (radius, rim distance) are the same, in order", function()
        local function first_calls(on)
            local seen, order = {}, {}
            local function rec(tag, key)
                local k = tag .. ":" .. tostring(key)
                if not seen[k] then
                    seen[k] = true
                    table.insert(order, k)
                end
            end
            local gbr, rim = Bridge.get_base_radius, Bridge.rim_distance_inches
            Bridge.get_base_radius = function(guid)
                rec("r", guid)
                return gbr(guid)
            end
            Bridge.rim_distance_inches = function(a, b)
                rec("d", tostring(a) .. ">" .. tostring(b))
                return rim(a, b)
            end
            State.init()
            Engagement.reset()
            Bridge._base_radius_cache = {}
            State.terrain_pieces = {}
            State.husks = {}
            State.current_phase = "action"
            State.initiative = "player2"
            Bot._levels = {}
            charge_board()
            State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
            Bot.set_level("player2", "hard")
            Movement.QUERY_MEMO = on
            local ok, res = pcall(Bot.unit_order, "player2")
            Movement.QUERY_MEMO = true
            Bridge.get_base_radius, Bridge.rim_distance_inches = gbr, rim
            assert.is_true(ok, tostring(res))
            return order, res
        end
        local on, res_on = first_calls(true)
        local off, res_off = first_calls(false)
        assert.is_true(#on > 5)
        assert.are.same(off, on)
        assert.are.same(res_off, res_on)
    end)
end)

-- ========================================================================
-- LH. The hoisted rim trace
-- ========================================================================

describe("S101b LH: Movement.LOS_BASE_HOIST", function()
    local function los_both(...)
        local args = table.pack(...)
        return both_ways(Movement, "LOS_BASE_HOIST", function()
            return Movement.has_los_to_base(table.unpack(args, 1, args.n))
        end)
    end

    local function screened_board()
        unit("S", "player1", { 0, 1, 0 })
        unit("T", "player2", { 8, 1, 0 }, 1.0)
        unit("M1", "player2", { 3, 1, 0.1 }, 0.6)
        unit("M2", "player1", { 5, 1, -1.2 }, 0.9)
        unit("M3", "player2", { 5.5, 1, 1.3 }, 0.5)
        State.husks = {
            h1 = { guid = "husk_g", base_radius = 0.8, position = { 6.5, 1, 0.9 } },
            h2 = { guid = "", position = { 2, 1, -0.6 } },
        }
        region_piece("rock", 6.6, -0.6, 6.9, 0.3)
    end

    it("LH1. a grid of targets and radii, every flag combination: the same result, `via` included", function()
        screened_board()
        local n, rim_cleared = 0, 0
        for _, inline in ipairs({ true, false }) do
            Movement.LOS_INLINE = inline
            for x = 5, 10, 0.5 do
                for z = -2.5, 2.5, 0.5 do
                    for _, r in ipairs({ 0.4, 1.0, 1.6 }) do
                        for _, ex in ipairs({ { "standee_S", "standee_T" }, { "S" }, {} }) do
                            for _, o in ipairs({ false, { ignore_units = true } }) do
                                local on, off = los_both({ 0, 1, 0 }, { x, 1, z }, r, ex, o or nil)
                                assert.is_true(deep_equal(on[1], off[1]), x .. "," .. z .. " r" .. r)
                                n = n + 1
                                if on[1].via then
                                    rim_cleared = rim_cleared + 1
                                end
                            end
                        end
                    end
                end
            end
        end
        Movement.LOS_INLINE = true
        assert.is_true(n > 1000)
        assert.is_true(rim_cleared > 20, "fixture: rim samples decide some answers")
    end)

    it("LH2. switch off = the old path; a REPLACED has_los is honoured (the hoist steps aside)", function()
        screened_board()
        local entered = count_calls(Movement, "_los_to_base_hoisted")
        Movement.LOS_BASE_HOIST = false
        Movement.has_los_to_base({ 0, 1, 0 }, { 8, 1, 0 }, 1.0, { "standee_S", "standee_T" })
        assert.are.equal(0, entered[1])
        Movement.LOS_BASE_HOIST = true
        Movement.has_los_to_base({ 0, 1, 0 }, { 8, 1, 0 }, 1.0, { "standee_S", "standee_T" })
        assert.are.equal(1, entered[1])
        local traced = 0
        local stock = rawget(Movement, "has_los")
        stub(Movement, "has_los", function(...)
            traced = traced + 1
            return stock(...)
        end)
        Movement.has_los_to_base({ 0, 1, 0 }, { 8, 1, 0 }, 1.0, { "standee_S", "standee_T" })
        assert.are.equal(1, entered[1], "not entered with has_los replaced")
        assert.is_true(traced > 1, "the replaced tracer ran the centre and the rim")
    end)

    -- every Movement.base_radius_of read (entity key) and every terrain call
    -- (its arguments), in order
    local function trace_reads(on, ...)
        local args = table.pack(...)
        local radius_reads, first, seen, terrain = {}, {}, {}, {}
        local brf, seg = Movement.base_radius_of, Terrain.segment_blocked_by_region
        Movement.base_radius_of = function(entity, d)
            local key = type(entity) == "table" and (entity.guid or "?") or tostring(entity)
            table.insert(radius_reads, key)
            if not seen[key] then
                seen[key] = true
                table.insert(first, key)
            end
            return brf(entity, d)
        end
        Terrain.segment_blocked_by_region = function(a, b, kinds)
            table.insert(terrain, string.format("%.17g,%.17g>%.17g,%.17g", a[1], a[3], b[1], b[3]))
            return seg(a, b, kinds)
        end
        Movement.LOS_BASE_HOIST = on
        local ok, res = pcall(Movement.has_los_to_base, table.unpack(args, 1, args.n))
        Movement.LOS_BASE_HOIST = true
        Movement.base_radius_of, Terrain.segment_blocked_by_region = brf, seg
        assert.is_true(ok, tostring(res))
        return first, terrain, res, radius_reads
    end

    it("LH3. the same FIRST radius reads in the same order, and the same terrain calls in the same order", function()
        screened_board()
        -- a husk with a position but no coordinates: its radius is read, it never blocks
        State.husks.h3 = { guid = "husk_nocoord", position = {} }
        for _, c in ipairs({
            { { 0, 1, 0 }, { 8, 1, 0 }, 1.0, { "standee_S", "standee_T" } },
            { { 0, 1, 0 }, { 8, 1, 0 }, 1.0, { "standee_S", "standee_T" }, { ignore_units = true } },
            { { 0, 1, 0 }, { 9, 1, 2 }, 0.7, { "S" } },
            { { 0, 1, 0 }, { 3, 1, 0.1 }, 0.6, nil }, -- target inside M1's disc
        }) do
            local f_on, t_on, r_on, all_on = trace_reads(true, c[1], c[2], c[3], c[4], c[5])
            local f_off, t_off, r_off, all_off = trace_reads(false, c[1], c[2], c[3], c[4], c[5])
            assert.are.same(f_off, f_on)
            assert.are.same(t_off, t_on)
            assert.is_true(deep_equal(r_on, r_off))
            assert.is_true(#all_on <= #all_off)
        end
        local f = trace_reads(true, { 0, 1, 0 }, { 8, 1, 0 }, 1.0, { "standee_S", "standee_T" })
        assert.is_true(#f >= 5, "every model's radius was read")
    end)

    it("LH4. boundaries: a clear centre, a radius nil / NaN / 0 / negative, a target with no coordinates", function()
        screened_board()
        local nan = 0 / 0
        local cases = {
            { { 0, 1, 0 }, { 0, 1, 5 }, 1.0, nil }, -- clear centre: no sample
            { { 0, 1, 0 }, { 8, 1, 0 }, nil, nil },
            { { 0, 1, 0 }, { 8, 1, 0 }, nan, nil },
            { { 0, 1, 0 }, { 8, 1, 0 }, 0, nil },
            { { 0, 1, 0 }, { 8, 1, 0 }, -1, nil },
            { { 0, 1, 0 }, {}, 1.0, nil },
            { { x = 0, y = 1, z = 0 }, { x = 8, y = 1, z = 0 }, 1.0, nil },
            { { 0, 1, 0 }, { 0, 1, 0 }, 1.0, nil }, -- zero-length centre line
        }
        for i, c in ipairs(cases) do
            local on, off = los_both(c[1], c[2], c[3], c[4])
            assert.is_true(deep_equal(on[1], off[1]), "case " .. i)
        end
        -- a disc that grazes the line exactly at the threshold (centre-to-line == r - 0.001)
        State.units.M1.position = { 3, 1, 0.5 - 0.001 }
        State.units.M1.base_radius = 0.5
        for _, dz in ipairs({ 0, 1e-12, -1e-12 }) do
            State.units.M1.position = { 3, 1, 0.499 + dz }
            local on, off = los_both({ 0, 1, 0 }, { 8, 1, 0 }, 1.0, { "standee_S", "standee_T" })
            assert.is_true(deep_equal(on[1], off[1]))
        end
    end)

    it(
        "LH6. LOS_INLINE off, or a REPLACED _model_blockers_inline / _disc_blocks_segment: the pre-S101b path",
        function()
            screened_board()
            local entered = count_calls(Movement, "_los_to_base_hoisted")
            local args = { { 0, 1, 0 }, { 8, 1, 0 }, 1.0, { "standee_S", "standee_T" } }
            local function call()
                return Movement.has_los_to_base(args[1], args[2], args[3], args[4])
            end
            call()
            assert.are.equal(1, entered[1], "fixture: stock, the hoist runs")
            -- LOS_INLINE off: has_los runs the closures; the hoist must step aside
            -- and the old rim trace (has_los per sample) run instead. has_los
            -- itself is NOT spied here: a replaced has_los is a sibling gate
            -- that would step the hoist aside on its own.
            Movement.LOS_INLINE = false
            local r_off = call()
            assert.are.equal(1, entered[1], "LOS_INLINE off: not entered")
            Movement.LOS_INLINE = true
            local r_on = call()
            assert.are.equal(2, entered[1])
            assert.is_true(deep_equal(r_on, r_off))
            -- a replaced sweep: honoured on every sample, the hoist steps aside
            for _, key in ipairs({ "_model_blockers_inline", "_disc_blocks_segment" }) do
                local n = count_calls(Movement, key)
                local e0 = entered[1]
                local r = call()
                assert.are.equal(e0, entered[1], key .. " replaced: not entered")
                assert.is_true(n[1] > 1, key .. ": the replacement ran")
                assert.is_true(deep_equal(r_on, r))
                pop_stub()
                call()
                assert.are.equal(e0 + 1, entered[1], key .. " restored: entered again")
            end
        end
    )

    it(
        "LH7. radii are FIRST read in the same order, each run from an EMPTY Bridge cache, early exits included",
        function()
            -- the models measure through Bridge.get_base_radius (no override); a
            -- fake Bridge cache records each guid's first (uncached) read
            local RADII = { gS = 0.5, gT = 1.0, gM1 = 0.6, gM2 = 0.9, gM3 = 0.5, husk_g = 0.8 }
            local function model(id, owner, pos, guid)
                State.add_test_unit({
                    unit_id = id,
                    owner = owner,
                    card_name = "Knight of Astaris",
                    position = pos,
                    guid = guid,
                    stats = { acc = 3, def = 12, spd = 6, rng = 0, pow = "3/1", hp = 6 },
                })
            end
            model("S", "player1", { 0, 1, 0 }, "gS")
            model("T", "player2", { 8, 1, 0 }, "gT")
            model("M1", "player2", { 3, 1, 0.1 }, "gM1")
            model("M2", "player1", { 5, 1, -1.2 }, "gM2")
            model("M3", "player2", { 5.5, 1, 1.3 }, "gM3")
            State.husks =
                { h1 = { guid = "husk_g", position = { 6.5, 1, 0.9 } }, h2 = { guid = "", position = { 2, 1, -0.6 } } }
            local function first_reads(on, a, b, r, ex)
                local cache, first = {}, {}
                stub(Bridge, "get_base_radius", function(guid)
                    if cache[guid] then
                        return cache[guid]
                    end
                    table.insert(first, tostring(guid))
                    cache[guid] = RADII[guid] or 0.5
                    return cache[guid]
                end)
                Bridge._base_radius_cache = {}
                Movement.LOS_BASE_HOIST = on
                local res = Movement.has_los_to_base(a, b, r, ex)
                Movement.LOS_BASE_HOIST = true
                pop_stub()
                return first, res
            end
            local cases = {
                { { 0, 1, 0 }, { 0, 1, 6 }, 1.0, { "gS" } }, -- the centre line is clear: no sample
                { { 0, 1, 0 }, { 8, 1, 0 }, nil, { "gS", "gT" } }, -- blocked, no radius: the centre only
                { { 0, 1, 0 }, { 8, 1, 0 }, 1.0, { "gS", "gT" } }, -- blocked: the rim decides
                { { 0, 1, 0 }, { 3, 1, 2.2 }, 0.9, { "gS" } }, -- a rim sample clears early
                { { 0, 1, 0 }, { 8, 1, 0 }, 1.0, { "S" } }, -- T itself blocks every line
            }
            -- and every target on a grid whose answer a rim sample decides
            for x = 2, 10, 0.5 do
                for z = -3, 3, 0.5 do
                    local c = { { 0, 1, 0 }, { x, 1, z }, 1.2, { "gS" } }
                    local _, r = first_reads(true, c[1], c[2], c[3], c[4])
                    if r.via then
                        table.insert(cases, c)
                    end
                end
            end
            local rim_cleared, exits = 0, 0
            for i, c in ipairs(cases) do
                local f_on, r_on = first_reads(true, c[1], c[2], c[3], c[4])
                local f_off, r_off = first_reads(false, c[1], c[2], c[3], c[4])
                assert.are.same(f_off, f_on, "case " .. i)
                assert.is_true(deep_equal(r_on, r_off), "case " .. i)
                assert.is_true(#f_on >= 4, "case " .. i .. ": the radii were read")
                if r_on.via then
                    rim_cleared = rim_cleared + 1
                end
                if r_on.clear and not r_on.via then
                    exits = exits + 1
                end
            end
            assert.is_true(rim_cleared >= 1, "fixture: a rim sample decides one case")
            assert.is_true(exits >= 1, "fixture: one case exits on the centre line")
        end
    )

    it("LH5. a seeded stress: random boards, random lines, every answer the same", function()
        local rnd = lcg(101)
        for board = 1, 12 do
            State.units = {}
            State.husks = {}
            State.terrain_pieces = {}
            for i = 1, 9 do
                unit(
                    "u" .. i,
                    i % 2 == 0 and "player1" or "player2",
                    { rnd() * 20 - 10, 1, rnd() * 20 - 10 },
                    0.3 + rnd()
                )
            end
            State.husks.hh =
                { guid = (board % 2 == 0) and "hg" or "", position = { rnd() * 10 - 5, 1, rnd() * 10 - 5 } }
            local x0, z0 = rnd() * 16 - 8, rnd() * 16 - 8
            region_piece("r" .. board, x0, z0, x0 + rnd() * 3 + 0.2, z0 + rnd() * 3 + 0.2)
            for _ = 1, 40 do
                local a = { rnd() * 20 - 10, 1, rnd() * 20 - 10 }
                local b = { rnd() * 20 - 10, 1, rnd() * 20 - 10 }
                local ex = { "standee_u" .. math.floor(rnd() * 9 + 1) }
                local on, off = los_both(a, b, rnd() * 1.5, ex, (rnd() < 0.3) and { ignore_units = true } or nil)
                assert.is_true(deep_equal(on[1], off[1]))
            end
        end
    end)
end)

-- ========================================================================
-- EP. The pruned capsule walk
-- ========================================================================

describe("S101b EP: Terrain.EDGE_PRUNE", function()
    -- an L-shaped (concave) region and a thin diagonal one
    local L = { { 2, -1 }, { 6, -1 }, { 6, 0 }, { 3, 0 }, { 3, 3 }, { 2, 3 } }
    local DIAG = { { -4, -4 }, { -3.9, -4.1 }, { -1, -1.1 }, { -1.1, -1 } }

    local function fp_of(poly)
        return Geometry.make_footprint({ poly }, { poly[1][1], poly[1][2] }, 0)
    end

    local function within_both(a, b, fp, r)
        return both_ways(Terrain, "EDGE_PRUNE", function()
            return Terrain._segment_within_footprint(a, b, fp, r, r * r)
        end)
    end

    it("EP1. the answer equals the full walk's `<= r_sq` on a grid, both polygons, several radii", function()
        local n, yes = 0, 0
        for _, poly in ipairs({ L, DIAG }) do
            local fp = fp_of(poly)
            for x = -6, 8, 0.5 do
                for z = -6, 5, 0.5 do
                    for _, r in ipairs({ 0, 0.3, 0.75, 1.5 }) do
                        local a, b = { x, z }, { 7 - x * 0.5, 4 - z }
                        local on, off = within_both(a, b, fp, r)
                        local full = (function()
                            Terrain.EDGE_PRUNE = false
                            local v = Terrain._segment_within_footprint(a, b, fp, r, r * r)
                            Terrain.EDGE_PRUNE = true
                            return v
                        end)()
                        assert.are.equal(off[1], on[1])
                        assert.are.equal(full, on[1])
                        n = n + 1
                        yes = yes + (on[1] and 1 or 0)
                    end
                end
            end
        end
        assert.is_true(n > 2000)
        assert.is_true(yes > 100 and yes < n - 100, "fixture: both answers occur")
    end)

    it("EP2. the box boundary: a segment exactly r (+/- a hair, +/- the slack) from an edge", function()
        local fp = fp_of({ { 0, 0 }, { 1, 0 }, { 1, 1 }, { 0, 1 } })
        local slack = Terrain.EDGE_PRUNE_SLACK
        for _, r in ipairs({ 0, 0.5, 1.25 }) do
            for _, gap in ipairs({
                r,
                r + 1e-12,
                r - 1e-12,
                r + slack,
                r + slack + 1e-12,
                r + slack - 1e-12,
                r + 2 * slack,
            }) do
                -- a segment `gap` from each side of the square: right, left,
                -- above, below (each of the four box terms decides one)
                for _, seg in ipairs({
                    { { 1 + gap, -2 }, { 1 + gap, 3 } },
                    { { -gap, 3 }, { -gap, -2 } },
                    { { -2, 1 + gap }, { 3, 1 + gap } },
                    { { 3, -gap }, { -2, -gap } },
                }) do
                    local on, off = within_both(seg[1], seg[2], fp, r)
                    assert.are.equal(off[1], on[1], "r=" .. r .. " gap=" .. gap)
                    -- (outside the square; a crossing segment is the callers' own test)
                    if gap >= 0 then
                        assert.are.equal(gap <= r, on[1], "r=" .. r .. " gap=" .. gap)
                    end
                end
            end
        end
    end)

    it("EP3. switch off = the full walk (every edge measured); a REPLACED distance reader is honoured", function()
        local fp = fp_of(L)
        local calls = count_calls(Geometry, "_segment_to_segment_distance_sq")
        -- a far segment: the prune measures nothing ... but the reader is replaced
        -- (count_calls), so the full walk runs: every edge
        Terrain._segment_within_footprint({ 20, 20 }, { 21, 21 }, fp, 0.5, 0.25)
        assert.are.equal(#L, calls[1], "a replaced reader: the full walk")
        saved[#saved].tbl[saved[#saved].key] = saved[#saved].val
        table.remove(saved)
        -- stock reader: count through the per-edge reader underneath it instead
        local pts = count_calls(Geometry, "_point_to_segment_distance_sq")
        -- a replaced point reader also turns the prune off
        Terrain._segment_within_footprint({ 20, 20 }, { 21, 21 }, fp, 0.5, 0.25)
        assert.are.equal(#L * 4, pts[1])
        saved[#saved].tbl[saved[#saved].key] = saved[#saved].val
        table.remove(saved)
        Terrain.EDGE_PRUNE = false
        assert.is_false(Terrain._segment_within_footprint({ 20, 20 }, { 21, 21 }, fp, 0.5, 0.25))
        Terrain.EDGE_PRUNE = true
        assert.is_false(Terrain._segment_within_footprint({ 20, 20 }, { 21, 21 }, fp, 0.5, 0.25))
    end)

    it("EP4. NaN / non-number / infinite inputs answer as the full walk does", function()
        local nan, inf = 0 / 0, math.huge
        local fp = fp_of(L)
        for _, c in ipairs({
            { { nan, 0 }, { 5, 5 }, 0.5 },
            { { 0, 0 }, { 5, nan }, 0.5 },
            { { 0, 0 }, { 5, 5 }, inf },
            { { 0, 0 }, { 5, 5 }, nan },
            { { -inf, 0 }, { 5, 5 }, 0.5 },
            { { 0, 0 }, { 0, 0 }, 0.5 },
        }) do
            local on, off = both_ways(Terrain, "EDGE_PRUNE", function()
                return pcall(Terrain._segment_within_footprint, c[1], c[2], fp, c[3], c[3] * c[3])
            end)
            assert.are.equal(off[1], on[1])
            assert.are.equal(tostring(off[2]), tostring(on[2]))
        end
        -- a polygon with a NaN vertex: its edges are always measured
        local bad = { polygons = { { { 0, 0 }, { nan, 1 }, { 1, 1 }, { 1, 0 } } } }
        for _, x in ipairs({ -3, 0.5, 4 }) do
            local on, off = within_both({ x, -3 }, { x, 4 }, bad, 0.5)
            assert.are.equal(off[1], on[1])
        end
        local poly_with_inf = { polygons = { { { 0, 0 }, { inf, 1 }, { 1, 1 } } } }
        local on, off = within_both({ 3, -3 }, { 3, 4 }, poly_with_inf, 0.5)
        assert.are.equal(off[1], on[1])
    end)

    it("EP5. band_blocked_by_region and base_path_enters_terrain: the same answers over a grid", function()
        local rock = region_piece("rock", 2, -1, 6, 3, "tall", L)
        rock.skills = { { name = "Hazardous", level = 2 } }
        region_piece("diag", -4, -4.1, -1, -1, "short", DIAG)
        for x = -6, 8, 0.75 do
            for z = -5, 5, 0.75 do
                for _, r in ipairs({ 0.4, 0.9 }) do
                    local a, b = { x, 0, z }, { 7 - x * 0.4, 0, 3 - z }
                    local on, off = both_ways(Terrain, "EDGE_PRUNE", function()
                        return Terrain.band_blocked_by_region(a, b, r, { tall = true, short = true })
                    end)
                    assert.are.equal(off[1], on[1])
                    assert.is_true(rawequal(off[2], on[2]))
                    local e_on, e_off = both_ways(Terrain, "EDGE_PRUNE", function()
                        return Terrain.base_path_enters_terrain(a, b, r, rock)
                    end)
                    assert.are.equal(e_off[1], e_on[1])
                end
            end
        end
    end)
end)

-- ========================================================================
-- MD. The pruned minimum distance
-- ========================================================================

describe("S101b MD: Geometry.MIN_DIST_PRUNE", function()
    local function rand_poly(rnd, cx, cz, n, r)
        local poly = {}
        for i = 1, n do
            local ang = (2 * math.pi * i) / n
            local rr = r * (0.5 + rnd())
            poly[i] = { cx + rr * math.cos(ang), cz + rr * math.sin(ang) }
        end
        return poly
    end

    local function md_both(fa, fb)
        return both_ways(Geometry, "MIN_DIST_PRUNE", function()
            return Geometry.polygon_min_distance(fa, fb)
        end)
    end

    it(
        "MD1. the SAME number (bit for bit) over seeded random polygon pairs, multi-polygon footprints included",
        function()
            local rnd = lcg(7)
            local nonzero = 0
            for _ = 1, 300 do
                local pa =
                    { rand_poly(rnd, rnd() * 20 - 10, rnd() * 20 - 10, 3 + math.floor(rnd() * 20), 1 + rnd() * 4) }
                if rnd() < 0.3 then
                    table.insert(pa, rand_poly(rnd, rnd() * 20 - 10, rnd() * 20 - 10, 5, 1))
                end
                local pb =
                    { rand_poly(rnd, rnd() * 20 - 10, rnd() * 20 - 10, 3 + math.floor(rnd() * 30), 1 + rnd() * 4) }
                if rnd() < 0.3 then
                    table.insert(pb, rand_poly(rnd, rnd() * 20 - 10, rnd() * 20 - 10, 7, 2))
                end
                local fa = Geometry.make_footprint(pa, { 0, 0 }, 0)
                local fb = Geometry.make_footprint(pb, { 0, 0 }, 0)
                local on, off = md_both(fa, fb)
                assert.is_true(on[1] == off[1], string.format("%.17g vs %.17g", on[1], off[1]))
                if on[1] > 0 then
                    nonzero = nonzero + 1
                end
            end
            assert.is_true(nonzero > 100, "fixture: most pairs are apart")
        end
    )

    it("MD2. the prune's boundary on each axis side: a polygon just inside / at / beyond sqrt(min) + slack", function()
        -- A: the unit square. B's FIRST polygon sets the running minimum (3,
        -- far to the left); the SECOND sits `g` away on one of A's four sides,
        -- g just under 3 (it must lower the minimum: never pruned), at 3, and
        -- at the prune threshold 3 + slack (+/- a hair).
        local slack = Geometry.MIN_DIST_SLACK
        local a = Geometry.make_footprint({ { { 0, 0 }, { 1, 0 }, { 1, 1 }, { 0, 1 } } }, { 0, 0 }, 0)
        local first = { { -4, 0 }, { -3.5, 0 }, { -3.5, 1 }, { -4, 1 } }
        local function square(x0, z0)
            return { { x0, z0 }, { x0 + 0.5, z0 }, { x0 + 0.5, z0 + 0.5 }, { x0, z0 + 0.5 } }
        end
        local n = 0
        for _, g in ipairs({ 3 - 1e-9, 3 - 1e-12, 3, 3 + 1e-12, 3 + slack - 1e-12, 3 + slack, 3 + slack + 1e-12 }) do
            for _, second in ipairs({
                square(1 + g, 0.2), -- right of A
                square(-g - 0.5, 0.2), -- left (beside the first)
                square(0.2, 1 + g), -- above
                square(0.2, -g - 0.5), -- below
            }) do
                local b = Geometry.make_footprint({ first, second }, { 0, 0 }, 0)
                local on, off = md_both(a, b)
                assert.is_true(on[1] == off[1], "g " .. g)
                if g < 3 then
                    assert.is_true(on[1] < 3, "the nearer polygon lowers the minimum")
                end
                n = n + 1
            end
        end
        assert.are.equal(28, n)
    end)

    it("MD3. switch off = the old walk; overlap still 0; a REPLACED distance reader is honoured", function()
        local a = Geometry.make_footprint({ { { 0, 0 }, { 1, 0 }, { 1, 1 }, { 0, 1 } } }, { 0, 0 }, 0)
        local b = Geometry.make_footprint({ { { 5, 0 }, { 6, 0 }, { 6, 1 }, { 5, 1 } } }, { 0, 0 }, 0)
        local c = Geometry.make_footprint({ { { 0.5, 0.5 }, { 2, 0.5 }, { 2, 2 } } }, { 0, 0 }, 0)
        local entered = count_calls(Geometry, "_min_edge_distance_sq_pruned")
        Geometry.MIN_DIST_PRUNE = false
        assert.are.equal(4, Geometry.polygon_min_distance(a, b))
        assert.are.equal(0, entered[1])
        Geometry.MIN_DIST_PRUNE = true
        assert.are.equal(4, Geometry.polygon_min_distance(a, b))
        assert.are.equal(1, entered[1])
        assert.are.equal(0, Geometry.polygon_min_distance(a, c))
        assert.are.equal(1, entered[1], "an overlap answers before the walk")
        local seg = count_calls(Geometry, "_segment_to_segment_distance_sq")
        assert.are.equal(4, Geometry.polygon_min_distance(a, b))
        assert.are.equal(16, seg[1], "a replaced reader: every pair measured")
        assert.are.equal(1, entered[1])
    end)

    it("MD4. NaN and empty polygons answer as the old walk does", function()
        local nan = 0 / 0
        local sq = { { 0, 0 }, { 1, 0 }, { 1, 1 }, { 0, 1 } }
        local cases = {
            {
                { polygons = { sq }, bounds = { min_x = 0, max_x = 1, min_z = 0, max_z = 1 } },
                {
                    polygons = { { { 5, 0 }, { nan, 1 }, { 6, 1 } } },
                    bounds = { min_x = 5, max_x = 6, min_z = 0, max_z = 1 },
                },
            },
            {
                { polygons = { sq }, bounds = { min_x = 0, max_x = 1, min_z = 0, max_z = 1 } },
                { polygons = { {} }, bounds = { min_x = 9, max_x = 9, min_z = 9, max_z = 9 } },
            },
            {
                {
                    polygons = { { { nan, nan }, { 1, 0 }, { 1, 1 } } },
                    bounds = { min_x = 0, max_x = 1, min_z = 0, max_z = 1 },
                },
                {
                    polygons = { { { 5, 0 }, { 6, 0 }, { 6, 1 } } },
                    bounds = { min_x = 5, max_x = 6, min_z = 0, max_z = 1 },
                },
            },
        }
        for i, c in ipairs(cases) do
            local on, off = both_ways(Geometry, "MIN_DIST_PRUNE", function()
                return pcall(Geometry.polygon_min_distance, c[1], c[2])
            end)
            assert.are.equal(off[1], on[1], "case " .. i)
            local x, y = on[2], off[2]
            assert.is_true(x == y or (x ~= x and y ~= y) or tostring(x) == tostring(y), "case " .. i)
        end
    end)

    it("MD5. Placement.validate_terrain_placement reads the same over a sweep of drops", function()
        region_piece("p1", -4, -4, 0, 0)
        region_piece("p2", 4, 2, 8, 7)
        local poly = { { -1, -1 }, { 1, -1 }, { 1.5, 0 }, { 1, 1 }, { -1, 1 } }
        local base = Geometry.make_footprint({ poly }, { 0, 0 }, 0)
        local n = 0
        for x = -8, 10, 0.5 do
            for z = -8, 10, 0.5 do
                local fp = Geometry.transform_footprint(base, { x, z }, (x * 17) % 90)
                local on, off = both_ways(Geometry, "MIN_DIST_PRUNE", function()
                    return Placement.validate_terrain_placement(fp)
                end)
                assert.are.equal(off[1], on[1])
                assert.are.equal(off[2], on[2])
                n = n + 1
            end
        end
        assert.is_true(n > 1000)
    end)
end)
