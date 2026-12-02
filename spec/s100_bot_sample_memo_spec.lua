-- S100: the move sampler is memoised for one decision (Bot._sample_memo).
--
-- Measured live: one Movement.find_move_path costs ~0.17 s inside TTS, and a
-- unit boxed in a pocket pays a whole route per sample. One action menu
-- sampled the SAME ally twice: Liastrum Stride's ally check
-- (_action_answers_normal -> Bot.castable_spells -> _spell_live ->
-- _unit_wanted -> _grant_benefit -> _move_worth -> Bot.granted_moves) and
-- Battle Cry's ally ranking (_skill_entries -> _rank_grant_allies ->
-- _grant_benefit -> ... -> Bot.granted_moves): same unit, same position,
-- same goal, same opts. The memo lives for one Bot.decision_answers call.
--
-- The board: the S100 route pocket (tall E x -8..-6 z -15..-5, tall N x
-- -12..-9 z -7.5..-5). "pal" (Spirit Shaman) sits in the pocket, so its fan
-- keeps nothing and the route runs; "me" (Spirit Shaman, Battle Cry) is the
-- active unit west of it; the foe stands east of the wall. A Hazardous 1
-- piece far off turns on the hazard lever's ally checks (_move_worth). The
-- hand holds Liastrum Stride (grant_move, allies).
--
-- Every unit is a REAL CARD_DB row (stats through Bridge._map_card_stats):
--   Spirit Shaman SPD 6, Battle Cry 1; Boneclaw Raider SPD 6.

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

local SHAMAN = "Spirit Shaman"
local RAIDER = "Boneclaw Raider"

local saved = {}

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function keep(tbl, key)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
end

local function card_unit(id, owner, pos, name)
    local card = CARD_DB[name]
    assert(card, "fixture drift: no CARD_DB row for " .. name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = name,
        position = pos,
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        health = stats.hp,
        base_radius = 0.75,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

local function rock(guid, x0, z0, x1, z1)
    local poly = { { x0, z0 }, { x1, z0 }, { x1, z1 }, { x0, z1 } }
    local fp = Geometry.make_footprint({ poly }, { (x0 + x1) / 2, (z0 + z1) / 2 }, 0)
    Terrain.register_terrain({
        guid = guid,
        card_name = "Route Rock " .. guid,
        position = { (x0 + x1) / 2, 0, (z0 + z1) / 2 },
        footprint = fp,
        regions = { { kind = "tall", polygon = poly } },
        skills = {},
    })
end

local function activate(uid)
    local owner = State.units[uid].owner
    State.activation_order = {
        last_player = (owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = owner
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
end

local function board()
    rock("E", -8, -15, -6, -5)
    rock("N", -12, -7.5, -9, -5)
    Terrain.register_terrain({
        guid = "HZ",
        card_name = "Memo Hazard",
        position = { 10, 0, 10 },
        radius = 1,
        regions = {},
        skills = { { name = "Hazardous", level = 1 } },
    })
    card_unit("me", "player1", { -14, 1, -12 }, SHAMAN)
    card_unit("pal", "player1", { -10, 1, -12 }, SHAMAN)
    card_unit("foe", "player2", { 6, 1, -12 }, RAIDER)
    State.players.player1.hand = { "Liastrum Stride" }
    State.players.player1.echo = 6
    activate("me")
    Bot.set_level("player1", "hard")
end

local function menu_decision()
    return {
        type = "action_choose_action",
        player_key = "player1",
        context = { unit_id = "me", ap = State.current_activation.ap },
    }
end

---The answers as comparable strings (label, action, destination).
local function shape(list)
    local out = {}
    for _, a in ipairs(list) do
        local v = type(a.value) == "table" and a.value or {}
        local dst = v.destination
        table.insert(
            out,
            tostring(a.label)
                .. (v.action and (" " .. tostring(v.action)) or "")
                .. (dst and string.format(" @%.4f,%.4f", dst[1], dst[3]) or "")
        )
    end
    return out
end

---Spies: the engine calls, and each RAW (uncached) sample with its cost.
local function spies()
    local n = { fmp = 0, vm = 0, raw = {}, raw_n = 0 }
    local rf, rv, rr = Movement.find_move_path, Movement.validate_move, Bot._sample_moves_raw
    stub(Movement, "find_move_path", function(...)
        n.fmp = n.fmp + 1
        return rf(...)
    end)
    stub(Movement, "validate_move", function(...)
        n.vm = n.vm + 1
        return rv(...)
    end)
    stub(Bot, "_sample_moves_raw", function(uid, ...)
        local f0, v0 = n.fmp, n.vm
        local res = rr(uid, ...)
        n.raw_n = n.raw_n + 1
        table.insert(n.raw, { uid = uid, fmp = n.fmp - f0, vm = n.vm - v0 })
        return res
    end)
    return n
end

local function copy(t)
    if type(t) ~= "table" then
        return t
    end
    local c = {}
    for k, v in pairs(t) do
        c[k] = copy(v)
    end
    return c
end

---Bot._route_hint / Bot._route_read, with State.units reduced to "is it".
local function hints()
    local out = {}
    for uid, h in pairs(Bot._route_hint) do
        out["hint:" .. tostring(uid)] = { goal = h.goal, round = h.round, units = h.units == State.units }
    end
    for uid, r in pairs(Bot._route_read) do
        out["read:" .. tostring(uid)] = { key = r.key, hinted = r.hinted, units = r.units == State.units }
    end
    return out
end

---How many raw samples `fn` takes.
local function raw_count(fn)
    local n = 0
    local rr = Bot._sample_moves_raw
    Bot._sample_moves_raw = function(...)
        n = n + 1
        return rr(...)
    end
    local ok, err = pcall(fn)
    Bot._sample_moves_raw = rr
    assert(ok, err)
    return n
end

before_each(function()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Templates.reset()
    Terrain.reset()
    Spells.reset()
    SpellsSwift.reset()
    APSkills.reset()
    Legacies.reset()
    ResolutionStack.reset()
    Phases._action_mode = nil
    State.current_phase = "action"
    State.round = 2
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.husks = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].hand = {}
        State.players[pk].echo = 0
        State.players[pk].mastery = 0
    end
    Bot.stop()
    Bot.eval_reset()
    Bot._levels = {}
    -- S106 amendment: these pins are the memo's call counts on a board whose
    -- commander has its ally 3" away; with key "post" its role post is where
    -- it stands (no sample at all), so the counts are pinned with the post off.
    Bot.TUNE_OFF = { player1 = { post = true }, player2 = { post = true } }
    keep(Bot.TUNE, "ROUTE")
    keep(Bot.TUNE, "HAZARD_AVOID")
    Bot.TUNE.ROUTE = true
    Bot.TUNE.HAZARD_AVOID = true
    Bot._route_hint = {}
    Bot._route_read = {}
    Bot._sample_memo = nil
    stub(_G, "printToAll", function() end)
    stub(Bridge, "show_spell_target_buttons", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
end)

after_each(function()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    Bot.stop()
    Bot._levels = {}
    Bot.TUNE_OFF = {}
    Bot._route_hint = {}
    Bot._route_read = {}
    Bot._sample_memo = nil
    State.bot_players = {}
    State.pending_decision = nil
    _tts_mock.restore()
end)

-- =========================================================================
describe("S100 SM -- one action menu samples each unit once", function()
    it("fixture: uncached, the Hard menu samples the ally twice", function()
        board()
        -- S111 (amended): "score_guard" spends no Battle Cry on a support
        -- unit's walk; this file pins the sample memo, read with it off.
        Bot.TUNE_OFF = { player1 = { post = true, score_guard = true }, player2 = { post = true, score_guard = true } }
        stub(Bot, "sample_moves", function(...)
            return Bot._sample_moves_raw(...)
        end)
        local n = spies()
        local labels = shape(Bot.decision_answers(menu_decision()))
        local by = {}
        for _, r in ipairs(n.raw) do
            by[r.uid] = (by[r.uid] or 0) + 1
        end
        assert.are.equal(2, by.pal, "Liastrum Stride's check and Battle Cry both sample pal")
        assert.are.equal(1, by.me)
        assert.is_true(n.raw[#n.raw].fmp > 0, "pal's sample routes (find_move_path runs)")
        local found = false
        for _, l in ipairs(labels) do
            found = found or l:find("Battle Cry", 1, true) ~= nil
        end
        assert.is_true(found, "Battle Cry is offered")
    end)

    it("the memo serves the second ask: one sample's cost, the same answers, the same hint", function()
        board()
        local real = Bot.sample_moves
        stub(Bot, "sample_moves", function(...)
            return Bot._sample_moves_raw(...)
        end)
        local n = spies()
        local ref = shape(Bot.decision_answers(menu_decision()))
        local ref_hints = hints()
        local base_f, base_v, base_raw = n.fmp, n.vm, n.raw_n
        local dup = n.raw[3]
        assert.are.equal("pal", dup.uid)
        Bot.sample_moves = real
        Bot._route_hint = {}
        Bot._route_read = {}
        Bot.eval_reset()
        local hits0 = Bot._sample_memo_hits
        local answers = shape(Bot.decision_answers(menu_decision()))
        assert.are.same(ref, answers)
        assert.are.equal(2, n.raw_n - base_raw, "one raw sample per unit (me, pal)")
        assert.are.equal(1, Bot._sample_memo_hits - hits0)
        assert.are.equal(base_f - dup.fmp, n.fmp - base_f, "find_move_path: one ally sample saved")
        assert.are.equal(base_v - dup.vm, n.vm - base_v, "validate_move: one ally sample saved")
        assert.are.same(ref_hints, hints(), "the route hint as the uncached build left it")
        assert.is_nil(Bot._sample_memo, "the memo closes with the decision")
        -- Measured on this board: uncached 8 searches / 35 validate_move,
        -- memoised 4 / 22 (pal's routed sample is 4 / 13).
        -- S105 amendment: the S105 fan (key "move_fan": +-15 rays, each
        -- refused ray bisected, up to MOVE_FAN_CALLS calls) and the scored
        -- menu's wider keep (key "move_score": MOVE_SCORE_KEEP) cost more:
        -- uncached 12 / 78, memoised 6 / 51. The memo's saving is the pin.
        -- S122 amendment: the edge slide (key "edge_slide") moves the fan's
        -- off-board points back onto the board, so they are judged and some
        -- search: uncached 14 / 75, memoised 7 / 48.
        assert.are.same({ 14, 75, 7, 48 }, { base_f, base_v, n.fmp - base_f, n.vm - base_v })
    end)

    it("a watchdog re-ask (a second build) rebuilds the same list and hint", function()
        board()
        local first = shape(Bot.decision_answers(menu_decision()))
        local h1 = hints()
        local n = spies()
        local second = shape(Bot.decision_answers(menu_decision()))
        assert.are.same(first, second)
        assert.are.same(h1, hints())
        assert.are.equal(2, n.raw_n, "a new decision samples afresh (no memo across decisions)")
    end)
end)

-- =========================================================================
describe("S100 SM -- a hit is the uncached second call", function()
    local function twice(memo)
        Bot._route_hint = {}
        Bot._route_read = {}
        Bot._sample_memo = memo
        local goal = Bot.move_goal("pal")
        local a = Bot.sample_moves("pal", goal)
        local s1 = copy(Bot._last_sample)
        local h1 = hints()
        Bot._last_sample = { calls = -1 }
        local b = Bot.sample_moves("pal", goal)
        local out = { a = a, b = b, s1 = s1, s2 = copy(Bot._last_sample), h1 = h1, h2 = hints() }
        Bot._sample_memo = nil
        return out
    end

    it("same list, same hint, and Bot._last_sample describes the returned sample", function()
        board()
        local plain = twice(nil)
        local cached = twice({})
        assert.is_true(#cached.a > 0 and cached.a[1].routed == true, "fixture: pal's moves are routed")
        assert.is_true((cached.s1.route_searches or 0) > 0)
        assert.are.same(plain.b, cached.b)
        assert.are.same(plain.h2, cached.h2)
        assert.are.same(cached.s1, cached.s2, "a hit restores the stats of the sample it serves")
        assert.are.same(plain.s2, cached.s2)
    end)

    it("callers get copies: mutating a returned list or entry never reaches the memo", function()
        board()
        Bot._sample_memo = {}
        local goal = Bot.move_goal("pal")
        local a = Bot.sample_moves("pal", goal)
        local keep_a = copy(a)
        a[1].lethal = true
        a[1].destination[1] = 999
        table.remove(a)
        local b = Bot.sample_moves("pal", goal)
        assert.are.same(keep_a, b)
        b[1].remaining = -1
        assert.are.same(keep_a, Bot.sample_moves("pal", goal))
        Bot._sample_memo = nil
    end)
end)

-- =========================================================================
describe("S100 SM -- nothing stale", function()
    it("an open memo re-samples when a unit, the goal, the mover, a husk, the cap or a lever changes", function()
        board()
        State.husks.h1 = { guid = "g_h1", position = { 0, 1, 10 }, active = true }
        Bot._sample_memo = {}
        local goal = Bot.move_goal("pal")
        assert.are.equal(
            1,
            raw_count(function()
                Bot.sample_moves("pal", goal)
                Bot.sample_moves("pal", goal)
            end)
        )
        local function again()
            return raw_count(function()
                Bot.sample_moves("pal", Bot.move_goal("pal"))
            end)
        end
        -- another unit moves (it could block a path)
        State.units.me.position = { -14, 1, -13 }
        assert.are.equal(1, again(), "another unit moved")
        -- the goal moves
        State.units.foe.position = { 6, 1, -11 }
        assert.are.equal(1, again(), "the goal moved")
        -- the mover moves
        State.units.pal.position = { -10, 1, -11.5 }
        assert.are.equal(1, again(), "the mover moved")
        -- another unit is hurt (a hazard tick can now kill differently)
        State.units.pal.health = State.units.pal.health - 1
        assert.are.equal(1, again(), "the mover was hurt")
        -- a husk is removed, then another appears
        State.husks.h1 = nil
        assert.are.equal(1, again(), "a husk was removed")
        State.husks.h2 = { guid = "g_h2", position = { 0, 1, 12 }, active = true }
        assert.are.equal(1, again(), "a husk appeared")
        -- a terrain piece moves
        State.terrain_pieces[#State.terrain_pieces].position = { 11, 0, 10 }
        assert.are.equal(1, again(), "a terrain piece moved")
        -- the goal's own point (a goal table that moved, the board unchanged)
        local g = Bot.move_goal("pal")
        Bot.sample_moves("pal", g)
        local g2 = { position = { g.position[1], g.position[2], g.position[3] + 1 } }
        for k, v in pairs(g) do
            if k ~= "position" then
                g2[k] = v
            end
        end
        assert.are.equal(
            1,
            raw_count(function()
                Bot.sample_moves("pal", g2)
            end),
            "the goal point"
        )
        -- the grant cap and a lever are part of the key
        assert.are.equal(
            1,
            raw_count(function()
                Bot.sample_moves("pal", Bot.move_goal("pal"), { max_inches = 3 })
            end),
            "a grant cap"
        )
        Bot.TUNE_OFF.player1 = { route = true }
        assert.are.equal(1, again(), "the route lever")
        Bot.TUNE_OFF.player1 = { hazard = true }
        assert.are.equal(1, again(), "the hazard lever")
        Bot.TUNE_OFF = {}
        -- the round
        State.round = 3
        assert.are.equal(1, again(), "a new round")
        assert.are.equal(0, again(), "and nothing changed: a hit")
        Bot._sample_memo = nil
    end)

    it("a husk removed, added, moved or spent is seen (the goal held fixed)", function()
        board()
        State.husks.h1 = { guid = "g_h1", position = { 0, 1, 10 }, active = true }
        local goal = { position = { 6, 1, -12 }, radius = 0.75, kind = "enemy", id = "foe" }
        local function again()
            return raw_count(function()
                Bot.sample_moves("pal", goal)
            end)
        end
        Bot._sample_memo = {}
        assert.are.equal(1, again())
        assert.are.equal(0, again(), "a hit")
        State.husks.h1.position = { 0, 1, 11 }
        assert.are.equal(1, again(), "a husk moved")
        State.husks.h1.active = false
        assert.are.equal(1, again(), "a husk spent")
        State.husks.h1 = nil
        assert.are.equal(1, again(), "a husk removed")
        State.husks.h2 = { guid = "g_h2", position = { 0, 1, 12 }, active = true }
        assert.are.equal(1, again(), "a husk added")
        Bot._sample_memo = nil
    end)

    it("no memo outside a decision, and a new tick closes any memo left open", function()
        board()
        local goal = Bot.move_goal("pal")
        assert.are.equal(
            2,
            raw_count(function()
                Bot.sample_moves("pal", goal)
                Bot.sample_moves("pal", goal)
            end)
        )
        Bot._sample_memo = {}
        Bot.tick()
        assert.is_nil(Bot._sample_memo)
    end)

    it("a board change between two decisions is seen", function()
        board()
        -- S118 (item 0): every move the menu has walks the Shaman ALONE into
        -- the Raider's reach (an enemy that can still act), which the S116
        -- joint filter refuses on purpose ("joint: into this round's reach"),
        -- leaving no move whose shape could depend on the foe. This example
        -- pins the memo, not that filter: the S116 / S118 keys are off. And
        -- with "post" its goal is the support post beside the boxed-in ally,
        -- where it already stands (the waiting move): "post" is off too.
        local off = { post = true }
        for _, k in ipairs(Bot.S116_KEYS) do
            off[k] = true
        end
        for _, k in ipairs(Bot.S118_KEYS) do
            off[k] = true
        end
        Bot.TUNE_OFF.player1 = off
        local first = shape(Bot.decision_answers(menu_decision()))
        State.units.foe.position = { 6, 1, -10 }
        local n = spies()
        local second = shape(Bot.decision_answers(menu_decision()))
        assert.are.equal(2, n.raw_n)
        assert.are_not.same(first, second)
    end)
end)
