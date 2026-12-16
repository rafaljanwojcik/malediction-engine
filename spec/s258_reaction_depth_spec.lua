-- S258: reaction depth.
--
--   T  The after-roll window's second pass (S257) protects only its own work. A throw in the attack's
--      continuation (resolve, damage, callbacks) after the window reaches the caller again, as before S257:
--        inline (nothing to answer): the caller's own pcall sees it;
--        after a prompt (the window was suspended): State.resolve_decision's pcall logs it once.
--      The continuation runs exactly once in each case.
--   D  A safety net against endless reaction loops: Actions.open_attack_window counts the attack windows open
--      at once (a window opened inside a reaction answered in another). Past Actions.ATTACK_WINDOW_MAX_DEPTH
--      the window is not opened: the attack goes on as if nobody reacted, one line per outermost chain.
--
-- Every unit is a REAL CARD_DB row: Boneclaw Raider (ACC 2, POW 4/2, DEF 12, HP 12), Arcane Sentinel
-- (Overwatch, RNG 10).

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local RAIDER = "Boneclaw Raider"
local WATCHER = "Arcane Sentinel"
local BREW = "Brewing Fate"
local RUSH = "Rush of Salvation"
local PRISTINE_EVENTS = Events.snapshot()
local PRISTINE_MAX = Actions.ATTACK_WINDOW_MAX_DEPTH

local saved = {}
local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local said = {}

local function chat()
    local out = {}
    for _, m in ipairs(said) do
        out[#out + 1] = tostring(m)
    end
    return table.concat(out, "\n")
end

local function count_said(needle)
    local n = 0
    for _, m in ipairs(said) do
        if tostring(m):find(needle, 1, true) then
            n = n + 1
        end
    end
    return n
end

local function card_unit(id, owner, pos, card_name, health)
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
        health = health or stats.hp,
    })
    State.units[id].card_guid = "card_" .. id
    State.units[id].attachment_guids = {}
    EffectRegistry.register_unit_skills(id)
    return id
end

local function activate(uid)
    local u = State.units[uid]
    State.activation_order = {
        last_player = (u.owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = u.owner
    State.initiative = u.owner
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
end

local function fresh()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Spells.reset()
    SpellsSwift.reset()
    Legacies.reset()
    ResolutionStack.reset()
    Templates.reset()
    Terrain.reset()
    Phases._move_continuation = nil
    Phases._move_continuation_owns_handoff = nil
    Phases._action_mode = nil
    Phases._reactive_chargers = {}
    State.current_phase = "action"
    State.round = 2
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.remote_players = {}
    State.relic_deck = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].hand = {}
        State.players[pk].discard = {}
        State.players[pk].echo = 20
        State.players[pk].mastery = 0
        State.players[pk].deck = { "Healing Light", "Healing Light", "Healing Light" }
    end
    UI_Decision.hide()
    said = {}
    stub(_G, "printToAll", function(msg)
        said[#said + 1] = msg
    end)
    stub(_G, "broadcastToAll", function() end)
    stub(Bridge, "show_spell_target_buttons", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
    stub(Bridge, "show_movement_range", function() end)
    stub(Bridge, "move_attachment_card_to_discard", function()
        return true
    end)
    stub(Bridge, "move_card_to_hand", function() end)
    stub(Bridge, "move_card_to_discard", function() end)
    stub(Bridge, "move_card_to_banish", function() end)
    stub(Bridge, "return_standee_to_origin", function() end)
    stub(Bridge, "return_relic_to_deck", function() end)
    stub(EffectRegistry, "reflow_attachment_cards", function()
        return 0
    end)
end

local function teardown()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    Actions.ATTACK_WINDOW_MAX_DEPTH = PRISTINE_MAX
    State.bot_players = {}
    State.remote_players = {}
    State.set_bot_driving(false)
    State.pending_decision = nil
    State._decision_queue = {}
    Combat._die_override = nil
    Combat._die_override_persist = false
    Phases._move_continuation = nil
    Phases._move_continuation_owns_handoff = nil
    Phases._reactive_chargers = {}
    _tts_mock.restore()
end

local function die(v)
    Combat._die_override = v
    Combat._die_override_persist = true
end

---Answer every prompt with `answer(pd)` until the active unit's menu (or nothing) is up.
local function drive(answer, limit)
    local seen = {}
    for _ = 1, limit or 80 do
        local pd = State.pending_decision
        if not pd then
            seen[#seen + 1] = "<none>"
            break
        end
        seen[#seen + 1] = pd.type .. "@" .. tostring(pd.player_key)
        if pd.type == "action_choose_action" or pd.type == "action_select_unit" then
            break
        end
        State.resolve_decision(answer(pd))
    end
    return seen
end

---Record the depth each attack window opens at (read inside the door, after its +1).
local function depth_spy()
    local seen = {}
    local real = SpellsSwift.check_timing_window
    stub(SpellsSwift, "check_timing_window", function(window_type, ctx, ...)
        if window_type == "attack_declared" or window_type == "after_attack_roll" or window_type == "hit_scored" then
            seen[#seen + 1] = Actions._attack_window_depth
        end
        return real(window_type, ctx, ...)
    end)
    return function()
        local m = 0
        for _, d in ipairs(seen) do
            if d > m then
                m = d
            end
        end
        return m, #seen, seen
    end
end

---Red's Raider a (active) and Blue's Raider d, engaged.
local function melee_board()
    card_unit("a", "player1", { 0, 1, 0 }, RAIDER, 30)
    card_unit("d", "player2", { 1.6, 1, 0 }, RAIDER, 30)
    activate("a")
    assert.is_true(Combat.validate_melee_attack("a", "d").valid, "fixture: a can melee d")
end

---Combat.resolve_attack throws once (the continuation after the after-roll window); returns the call count.
local function resolve_throws_once()
    local real = Combat.resolve_attack
    local calls = 0
    stub(Combat, "resolve_attack", function(...)
        calls = calls + 1
        if calls == 1 then
            error("s258 continuation boom")
        end
        return real(...)
    end)
    return function()
        return calls
    end
end

-- =========================================================================
-- T. A throw after the after-roll window reaches the caller
-- =========================================================================

describe("S258 T -- a throw in the attack's continuation after the after-roll window", function()
    before_each(fresh)
    after_each(teardown)

    it("T1. no reaction in hand (inline): the caller's pcall sees the throw; the continuation ran once", function()
        melee_board()
        die(15)
        local n = resolve_throws_once()
        local done = 0
        local ok, err = pcall(Actions.perform_attack, "a", "d", "melee", function()
            done = done + 1
        end)
        assert.is_false(ok, "the throw reached the caller: " .. chat())
        assert.is_truthy(tostring(err):find("s258 continuation boom", 1, true), tostring(err))
        assert.are.equal(1, n(), "the continuation ran once")
        assert.are.equal(0, count_said("second pass failed"), chat())
        assert.are.equal(0, Actions._attack_window_depth)
        assert.are.equal(0, done)
    end)

    it("T2. the defender passes a reaction (suspended): State.resolve_decision logs it once", function()
        melee_board()
        State.players.player2.hand = { BREW }
        die(15)
        local done = 0
        Actions.perform_attack("a", "d", "melee", function()
            done = done + 1
        end)
        assert.are.equal("swift_reaction", State.pending_decision and State.pending_decision.type)
        assert.are.equal("player2", State.pending_decision.player_key)
        assert.are.equal(1, Actions._attack_window_depth, "the suspended window is counted")
        local n = resolve_throws_once()
        local ok = pcall(State.resolve_decision, nil)
        assert.is_true(ok, "resolve_decision's own pcall holds it")
        assert.are.equal(1, n(), "the continuation ran once")
        assert.are.equal(1, count_said("s258 continuation boom"), chat())
        assert.are.equal(1, count_said("[decision callback failed]"), chat())
        assert.are.equal(0, count_said("second pass failed"), chat())
        assert.are.equal(0, Actions._attack_window_depth)
        assert.are.equal(0, done)
    end)

    it("T3. the attacker passes in the second pass (suspended there): logged once, ran once", function()
        melee_board()
        State.players.player1.hand = { BREW }
        die(15)
        Actions.perform_attack("a", "d", "melee", function() end)
        assert.are.equal("swift_reaction", State.pending_decision and State.pending_decision.type)
        assert.are.equal("player1", State.pending_decision.player_key, "the second pass is up")
        local n = resolve_throws_once()
        local ok = pcall(State.resolve_decision, nil)
        assert.is_true(ok)
        assert.are.equal(1, n(), "the continuation ran once")
        assert.are.equal(1, count_said("s258 continuation boom"), chat())
        assert.are.equal(0, count_said("second pass failed"), chat())
        assert.are.equal(0, Actions._attack_window_depth)
    end)

    it("T4. the second pass's own work throws (inline): logged, the roll goes on with the printed result", function()
        melee_board()
        die(15)
        local real_ban = Spells.spell_ban
        local reads = 0
        stub(Spells, "spell_ban", function(...)
            reads = reads + 1
            if reads == 3 then
                error("pass boom") -- declared 1, the roll's printed pass 2, its second pass 3
            end
            return real_ban(...)
        end)
        local done = 0
        local ok, err = pcall(Actions.perform_attack, "a", "d", "melee", function()
            done = done + 1
        end)
        assert.is_true(ok, tostring(err))
        assert.are.equal(1, count_said("second pass failed"), chat())
        assert.are.equal(1, done)
        assert.are.equal(0, Actions._attack_window_depth)
    end)
end)

-- =========================================================================
-- D. The depth counter and the stop
-- =========================================================================

describe("S258 D -- the attack-window depth", function()
    before_each(fresh)
    after_each(teardown)

    it("D1. a plain attack: each window opens at depth 1, and the depth is 0 after", function()
        melee_board()
        die(15)
        local peak = depth_spy()
        local done = 0
        Actions.perform_attack("a", "d", "melee", function()
            done = done + 1
        end)
        local m, windows, each = peak()
        assert.are.equal(1, done)
        assert.are.equal(3, windows, "declared, roll, hit")
        assert.are.same({ 1, 1, 1 }, each, "each through the door, counted while open")
        assert.are.equal(1, m, "the three windows of one attack never add up")
        assert.are.equal(0, Actions._attack_window_depth)
        assert.are.equal(0, count_said("Reaction chain too deep"))
    end)

    it("D2. a suspended window stays counted until answered, then 0", function()
        melee_board()
        State.players.player2.hand = { BREW }
        die(15)
        local done = 0
        Actions.perform_attack("a", "d", "melee", function()
            done = done + 1
        end)
        assert.are.equal(1, Actions._attack_window_depth)
        State.resolve_decision(nil)
        assert.are.equal(1, done)
        assert.are.equal(0, Actions._attack_window_depth)
    end)

    it("D3. the window's own work throws: the throw reaches the caller and the depth is 0", function()
        melee_board()
        die(15)
        stub(Spells, "spell_ban", function()
            error("window boom")
        end)
        local ok, err = pcall(Actions.perform_attack, "a", "d", "melee", function() end)
        assert.is_false(ok)
        assert.is_truthy(tostring(err):find("window boom", 1, true), tostring(err))
        assert.are.equal(0, Actions._attack_window_depth)
    end)

    it("D4. State.init, Actions.reset and an activation start zero it", function()
        Actions._attack_window_depth = 5
        State.init()
        assert.are.equal(0, Actions._attack_window_depth)
        Actions._attack_window_depth = 5
        Actions.reset()
        assert.are.equal(0, Actions._attack_window_depth)
        State.current_phase = "action"
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER, 30)
        Actions._attack_window_depth = 5
        activate("a")
        assert.are.equal(0, Actions._attack_window_depth)
    end)

    it("D5. a window still open across a reset does not decrement the new count", function()
        melee_board()
        State.players.player2.hand = { BREW }
        die(15)
        Actions.perform_attack("a", "d", "melee", function() end)
        assert.are.equal(1, Actions._attack_window_depth)
        Actions.reset_attack_window_depth()
        Actions._attack_window_depth = 2 -- two newer windows
        State.resolve_decision(nil) -- the stale window delivers
        assert.are.equal(2, Actions._attack_window_depth)
    end)

    it("D6. at the cap: one line, no window opened, the attack goes on as if nobody reacted", function()
        melee_board()
        State.players.player2.hand = { BREW }
        die(15)
        Actions.ATTACK_WINDOW_MAX_DEPTH = 0
        local done = 0
        Actions.perform_attack("a", "d", "melee", function()
            done = done + 1
        end)
        assert.is_nil(State.pending_decision and State.pending_decision.type == "swift_reaction" or nil)
        assert.are.equal(1, done)
        assert.are.equal(
            1,
            count_said("Reaction chain too deep (1): no further reactions are offered for this attack.")
        )
        assert.are.equal(1, #State.players.player2.hand, "Brewing Fate was not offered")
        assert.are.equal(0, Actions._attack_window_depth)
    end)
end)

-- =========================================================================
-- C. A real nested chain: Overwatch -> Rush of Salvation -> Overwatch on the absorber -> Rush -> Overwatch
-- =========================================================================

describe("S258 C -- a nested chain of attack windows", function()
    before_each(fresh)
    after_each(teardown)

    -- Red's m moves next to Blue's Sentinel h1 (Overwatch). Each shot's declared window is answered by a
    -- Rush of Salvation: ab1 runs to m, Blue's h2 shoots ab1; ab2 runs to ab1, Blue's h3 shoots ab2.
    local function board(rushes)
        card_unit("m", "player1", { 0, 1, 0 }, RAIDER, 30)
        card_unit("h1", "player2", { 1.6, 1, -2 }, WATCHER, 30)
        card_unit("ab1", "player1", { -6, 1, -2 }, RAIDER, 30)
        card_unit("ab2", "player1", { -8, 1, -2 }, RAIDER, 30)
        card_unit("h2", "player2", { -1.6, 1, -10 }, WATCHER, 30)
        card_unit("h3", "player2", { -3.2, 1, -12 }, WATCHER, 30)
        activate("m")
        State.players.player1.hand = {}
        for _ = 1, rushes do
            table.insert(State.players.player1.hand, RUSH)
        end
        die(15)
    end

    local plan = { h1 = "m", h2 = "ab1", h3 = "ab2" }
    local runs = { { "ab1", { -1.6, 1, -2 } }, { "ab2", { -3.2, 1, -2 } } }

    -- One Rush per depth (the chain re-check of a window that already got its Rush passes).
    local function answer_chain(log)
        local used = {}
        return function(pd)
            if pd.type == "overwatch" then
                local ctx = pd.context or {}
                local yes = plan[pd.unit_id] == ctx.mover_id
                if yes then
                    log[#log + 1] = "shot:" .. tostring(pd.unit_id)
                end
                return { overwatch = yes }
            end
            if pd.type == "swift_reaction" and pd.context.window_type == "attack_declared" then
                local depth = Actions._attack_window_depth
                local r = runs[depth]
                if r and not used[depth] then
                    used[depth] = true
                    log[#log + 1] = "rush:" .. r[1] .. "@" .. tostring(depth)
                    return { card_name = RUSH, targets = { r[1], r[2] } }
                end
            end
            return nil
        end
    end

    it("C1. under the cap: every prompt comes, the depth peaks at 3 and ends at 0", function()
        board(2)
        local peak = depth_spy()
        local log = {}
        Phases._action_move("m", { 0, 1, -2 })
        local seen = drive(answer_chain(log))
        local s = table.concat(seen, ", ") .. " || " .. table.concat(log, ", ") .. " || " .. chat()
        assert.are.same({ "shot:h1", "rush:ab1@1", "shot:h2", "rush:ab2@2", "shot:h3" }, log, s)
        assert.are.equal(3, (peak()), s)
        assert.are.equal(0, Actions._attack_window_depth, s)
        assert.are.equal(0, count_said("Reaction chain too deep"), s)
        assert.is_true(State.units.ab2.health < 30, "h3's shot hit ab2: " .. s)
        assert.are.equal("action_choose_action@player1", seen[#seen], s)
    end)

    it("C2. at a cap of 1: the shot inside the Rush gets no window, one line, and the chain still ends", function()
        board(2)
        Actions.ATTACK_WINDOW_MAX_DEPTH = 1
        local log = {}
        Phases._action_move("m", { 0, 1, -2 })
        local seen = drive(answer_chain(log))
        local s = table.concat(seen, ", ") .. " || " .. table.concat(log, ", ") .. " || " .. chat()
        assert.are.same({ "shot:h1", "rush:ab1@1", "shot:h2" }, log, s)
        assert.are.equal(1, #State.players.player1.hand, "the second Rush was never offered: " .. s)
        assert.are.equal(1, count_said("Reaction chain too deep (2): no further reactions are offered"), s)
        assert.is_true(State.units.ab1.health < 30, "h2's shot hit ab1: " .. s)
        assert.are.equal(30, State.units.m.health, s)
        assert.are.equal(0, Actions._attack_window_depth, s)
        assert.are.equal("action_choose_action@player1", seen[#seen], s)
    end)
end)
