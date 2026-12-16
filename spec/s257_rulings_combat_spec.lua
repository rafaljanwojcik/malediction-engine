-- S257: three owner rulings of 2026-12-16.
--
--   A  every attack opens the "declares an attack" window (owner: "any attack is an attack regardless if its
--      granted"): an engagement free hit, an Overwatch shot, a retaliating unit's Cleave free attack and Fang of
--      the Damned's free attack now open `attack_declared` (Rush of Salvation, Shifting Winds) as a normal attack
--      does. Overrides delegated ruling 30's "does NOT open" half.
--   B  Reaper's Edge against Everlasting Heart: the seat holding the initiative chooses which resolves first
--      (rulebook 14.4); a bot seat picks the branch better for its side; a lost or refused prompt keeps the Heart.
--   C  Entrap the Mind: the real owner's units get no free hits on their controlled-away unit, and a unit
--      defeated while controlled gives its mastery to the caster, never to its real owner.
--
-- Every fixture unit is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local RAIDER = "Boneclaw Raider"
local WATCHER = "Arcane Sentinel" -- Overwatch, RNG 10
local REVENANT = "Armored Revenant" -- Cleave, Counterattack
local COLLECTOR = "Jonru's Collector" -- cost 3
local HEART = "Everlasting Heart"
local EDGE = "Reaper's Edge"
local PRISTINE_EVENTS = Events.snapshot()

local saved = {}
local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local said = {}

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

local function ptype()
    return State.pending_decision and State.pending_decision.type or nil
end

local function powner()
    return State.pending_decision and State.pending_decision.player_key or nil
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

---Answer every prompt with `answer(pd)` until the active unit's menu (or nothing) is up.
local function drive(answer, limit)
    local seen = {}
    for _ = 1, limit or 60 do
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

---Spy on every attack window SpellsSwift is asked to open (the call goes through).
local function window_spy()
    local calls = {}
    local real = SpellsSwift.check_timing_window
    stub(SpellsSwift, "check_timing_window", function(window_type, ctx, ...)
        calls[#calls + 1] = { window = window_type, attacker_id = ctx and ctx.attacker_id }
        return real(window_type, ctx, ...)
    end)
    return function(window_type, attacker_id)
        local n = 0
        for _, c in ipairs(calls) do
            if c.window == window_type and (attacker_id == nil or c.attacker_id == attacker_id) then
                n = n + 1
            end
        end
        return n
    end
end

local function count_in(list, name)
    local n = 0
    for _, c in ipairs(list or {}) do
        if c == name then
            n = n + 1
        end
    end
    return n
end

-- =========================================================================
-- A. Every attack opens the declared window
-- =========================================================================

describe("S257 A -- every attack opens the attack_declared window", function()
    before_each(fresh)
    after_each(teardown)

    ---Red's Raider a1 is active; Blue's Raider r2 stands engaged with it.
    local function board()
        card_unit("a1", "player1", { 0, 1, 0 }, RAIDER, 30)
        card_unit("r2", "player2", { 1.6, 1, 0 }, RAIDER, 30)
        card_unit("far", "player2", { 20, 1, 20 }, RAIDER)
        activate("a1")
        Combat._die_override = 15
        Combat._die_override_persist = true
    end

    it("A1. an engagement free hit opens the declared window (and still the roll and hit windows)", function()
        board()
        local n = window_spy()
        Combat.resolve_retaliation("r2", "a1", function() end, "free_hit")
        assert.are.equal(1, n("attack_declared", "r2"))
        assert.are.equal(1, n("after_attack_roll", "r2"))
        assert.are.equal(1, n("hit_scored", "r2"))
    end)

    it("A2. Rush of Salvation answers a free hit: the absorber takes the swing", function()
        board()
        card_unit("ab", "player1", { -6, 1, 0 }, RAIDER, 30)
        State.players.player1.hand = { "Rush of Salvation" }
        local done = 0
        Combat.resolve_retaliation("r2", "a1", function()
            done = done + 1
        end, "free_hit")
        assert.are.equal("swift_reaction", ptype())
        assert.are.equal("player1", powner())
        assert.are.equal("attack_declared", State.pending_decision.context.window_type)
        State.resolve_decision({ card_name = "Rush of Salvation", targets = { "ab", { -1.6, 1, 0 } } })
        drive(function()
            return nil
        end)
        assert.are.equal(1, done)
        assert.are.equal(30, State.units.a1.health)
        assert.is_true(State.units.ab.health < 30)
    end)

    it("A3. a free hit provoked by a move: Rush answers it, then the mover moves on, once", function()
        -- a Revenant mover: the Raider has Nimble (no free hits on its moves)
        card_unit("a1", "player1", { 0, 1, 0 }, REVENANT, 30)
        card_unit("r2", "player2", { 1.6, 1, 0 }, RAIDER, 30)
        activate("a1")
        Combat._die_override = 15
        Combat._die_override_persist = true
        card_unit("ab", "player1", { -6, 1, 0 }, RAIDER, 30)
        State.players.player1.hand = { "Rush of Salvation" }
        local rushed = 0
        assert.are.same({ "r2" }, Engagement.get_retaliators("a1", "move"), "PRECONDITION: leaving r2 provokes")
        Phases._action_move("a1", { -3, 1, 0 })
        local seen = drive(function(pd)
            if pd.type == "swift_reaction" and pd.context.window_type == "attack_declared" then
                rushed = rushed + 1
                return { card_name = "Rush of Salvation", targets = { "ab", { -1.6, 1, 0 } } }
            end
            return nil
        end)
        local s = table.concat(seen, ", ")
        assert.are.equal(1, rushed, s)
        assert.are.equal(30, State.units.a1.health, "the free hit went to the absorber: " .. s)
        assert.is_true(State.units.ab.health < 30, s)
        local x = Movement.xyz(State.units.a1.position)
        assert.are.equal(-3, x, "the mover reached its destination: " .. s)
        assert.are.equal("action_choose_action@player1", seen[#seen], s)
        assert.is_nil(Phases._move_continuation)
    end)

    it("A4. an Overwatch shot opens the declared window", function()
        card_unit("m", "player1", { 0, 1, 0 }, RAIDER, 30)
        card_unit("h", "player2", { 1.6, 1, -2 }, WATCHER, 30)
        activate("m")
        Combat._die_override = 15
        Combat._die_override_persist = true
        local n = window_spy()
        Phases._action_move("m", { 0, 1, -2 })
        drive(function(pd)
            if pd.type == "overwatch" then
                return { overwatch = true }
            end
            return nil
        end)
        assert.is_true(State.units.h.exhausted, "the shot was taken")
        assert.are.equal(1, n("attack_declared", "h"))
        assert.are.equal(1, n("after_attack_roll", "h"))
        assert.are.equal(1, n("hit_scored", "h"))
    end)

    it("A5. Shifting Winds redirects a ranged Overwatch shot to another unit, mid-move", function()
        card_unit("m", "player1", { 0, 1, 0 }, RAIDER, 30)
        card_unit("t2", "player1", { 0, 1, -6 }, RAIDER, 30)
        card_unit("h", "player2", { 6, 1, -2 }, WATCHER, 30)
        activate("m")
        State.players.player1.hand = { "Shifting Winds" }
        Combat._die_override = 15
        Combat._die_override_persist = true
        local winds = 0
        Phases._action_move("m", { 0, 1, -2 })
        local seen = drive(function(pd)
            if pd.type == "overwatch" then
                return { overwatch = true }
            end
            if pd.type == "swift_reaction" and pd.context.window_type == "attack_declared" then
                winds = winds + 1
                return { card_name = "Shifting Winds", targets = { "t2" } }
            end
            return nil
        end)
        local s = table.concat(seen, ", ")
        assert.is_true(State.units.h.exhausted, "PRECONDITION: the shot was taken: " .. s)
        assert.are.equal(1, winds, s)
        assert.are.equal(30, State.units.m.health, "the mover is not hit: " .. s)
        assert.is_true(State.units.t2.health < 30, "the redirected shot hit t2: " .. s)
        assert.are.equal("action_choose_action@player1", seen[#seen], s)
        assert.is_nil(Phases._move_continuation)
    end)

    it("A6. Rush of Salvation answers an Overwatch shot: the absorber takes it, the move ends once", function()
        card_unit("m", "player1", { 0, 1, 0 }, RAIDER, 30)
        card_unit("h", "player2", { 1.6, 1, -2 }, WATCHER, 30)
        card_unit("ab", "player1", { -6, 1, -2 }, RAIDER, 30)
        activate("m")
        State.players.player1.hand = { "Rush of Salvation" }
        Combat._die_override = 15
        Combat._die_override_persist = true
        local rushed = 0
        Phases._action_move("m", { 0, 1, -2 })
        local seen = drive(function(pd)
            if pd.type == "overwatch" then
                return { overwatch = true }
            end
            if pd.type == "swift_reaction" and pd.context.window_type == "attack_declared" then
                rushed = rushed + 1
                return { card_name = "Rush of Salvation", targets = { "ab", { -1.6, 1, -2 } } }
            end
            return nil
        end)
        local s = table.concat(seen, ", ")
        assert.are.equal(1, rushed, s)
        assert.are.equal(30, State.units.m.health, s)
        assert.is_true(State.units.ab.health < 30, s)
        assert.are.equal("action_choose_action@player1", seen[#seen], s)
        assert.is_nil(Phases._move_continuation)
    end)

    it("A7. Cleave's free attack after a retaliation kill opens the declared window", function()
        card_unit("a1", "player1", { 0, 1, 0 }, RAIDER, 30)
        card_unit("cl", "player2", { 1.6, 1, 0 }, REVENANT, 30)
        activate("a1")
        Combat._die_override = 15
        Combat._die_override_persist = true
        local n = window_spy()
        Phases._drain_retaliation_cleave("cl", function() end)
        assert.are.equal("cleave_attack", ptype())
        State.resolve_decision({ target_id = "a1" })
        drive(function()
            return nil
        end)
        assert.is_true(State.units.a1.health < 30, "the free attack landed")
        assert.are.equal(1, n("attack_declared", "cl"))
        assert.are.equal(1, n("hit_scored", "cl"))
    end)

    it("A8. Fang of the Damned opens the declared window, and a Rush absorber takes the attack", function()
        board()
        card_unit("ab", "player2", { 6, 1, 0 }, RAIDER, 30)
        State.units.a1.attachments = { "Fang of the Damned" }
        State.players.player2.hand = { "Rush of Salvation" }
        local n = window_spy()
        local res = nil
        Actions.use_fang("a1", "r2", "melee", function(r)
            res = r
        end)
        local rushed = 0
        drive(function(pd)
            if pd.type == "swift_reaction" and pd.context.window_type == "attack_declared" then
                rushed = rushed + 1
                return { card_name = "Rush of Salvation", targets = { "ab", { 3.2, 1, 0 } } }
            end
            return nil
        end)
        assert.is_table(res)
        assert.is_true(res.valid)
        -- the window, then its chain re-check after the cast (the same window asked again)
        assert.is_true(n("attack_declared", "a1") >= 1)
        assert.are.equal(1, rushed, "one prompt: the re-check finds nothing left to cast")
        assert.are.equal(30, State.units.r2.health, "the defender is untouched")
        assert.is_true(State.units.ab.health < 30, "the absorber took Fang's attack")
    end)

    it("A9. a ranged Overwatch shot by an engaged holder: declared before the free hits (rules 6.3)", function()
        card_unit("m", "player1", { 0, 1, 0 }, RAIDER, 30)
        card_unit("h", "player2", { 6, 1, -2 }, WATCHER, 30)
        card_unit("e1", "player1", { 7.6, 1, -2 }, RAIDER, 30)
        activate("m")
        Combat._die_override = 15
        Combat._die_override_persist = true
        local order = {}
        local real_w = SpellsSwift.check_timing_window
        stub(SpellsSwift, "check_timing_window", function(wt, ctx, ...)
            if wt == "attack_declared" then
                order[#order + 1] = "declared:" .. tostring(ctx and ctx.attacker_id)
            end
            return real_w(wt, ctx, ...)
        end)
        local real_r = Combat.resolve_retaliation
        stub(Combat, "resolve_retaliation", function(rid, tid, cb, kind, opts)
            order[#order + 1] = tostring(kind) .. ":" .. tostring(rid)
            return real_r(rid, tid, cb, kind, opts)
        end)
        Phases._action_move("m", { 0, 1, -2 })
        drive(function(pd)
            if pd.type == "overwatch" then
                return { overwatch = true }
            end
            return nil
        end)
        assert.is_true(State.units.h.exhausted, "PRECONDITION: the shot was taken")
        local s = table.concat(order, ", ")
        assert.are.equal("declared:h", order[1], s)
        assert.are.equal("free_hit:e1", order[2], s)
    end)

    ---Red's m moves next to Blue's Sentinel h (ranged shot); Red holds Shifting Winds and sends the shot to `to`.
    local function overwatch_redirect(to)
        activate("m")
        State.players.player1.hand = { "Shifting Winds" }
        Combat._die_override = 15
        Combat._die_override_persist = true
        local winds = 0
        Phases._action_move("m", { 0, 1, -2 })
        local seen = drive(function(pd)
            if pd.type == "overwatch" then
                return { overwatch = true }
            end
            if pd.type == "swift_reaction" and pd.context.window_type == "attack_declared" then
                winds = winds + 1
                return { card_name = "Shifting Winds", targets = { to } }
            end
            return nil
        end)
        return table.concat(seen, ", "), winds, seen
    end

    it("A10. Shifting Winds sends an Overwatch shot onto a unit out of the holder's RNG: it is shot", function()
        card_unit("m", "player1", { 0, 1, 0 }, RAIDER, 30)
        card_unit("t2", "player1", { -6, 1, -5 }, RAIDER, 30)
        card_unit("h", "player2", { 6, 1, -2 }, WATCHER, 30)
        assert.is_false(Combat.validate_ranged_attack("h", "t2").valid, "PRECONDITION: t2 is out of h's reach")
        local s, winds, seen = overwatch_redirect("t2")
        assert.is_true(State.units.h.exhausted, "PRECONDITION: the shot was taken: " .. s)
        assert.are.equal(1, winds, s)
        assert.are.equal(30, State.units.m.health, s)
        assert.is_true(State.units.t2.health < 30, "the redirected shot hit t2: " .. s)
        assert.are.equal("action_choose_action@player1", seen[#seen], s)
        assert.is_nil(Phases._move_continuation)
    end)

    it("A11. Shifting Winds sends an Overwatch shot onto the holder itself: it is shot", function()
        card_unit("m", "player1", { 0, 1, 0 }, RAIDER, 30)
        card_unit("h", "player2", { 6, 1, -2 }, WATCHER, 30)
        local s, winds, seen = overwatch_redirect("h")
        assert.is_true(State.units.h.exhausted, "PRECONDITION: the shot was taken: " .. s)
        assert.are.equal(1, winds, s)
        assert.are.equal(30, State.units.m.health, s)
        assert.is_true(State.units.h.health < 30, "the holder shot itself: " .. s)
        assert.are.equal("action_choose_action@player1", seen[#seen], s)
        assert.is_nil(Phases._move_continuation)
    end)

    ---Red's Sentinel s carries Fang of the Damned and shoots Blue's x; Blue's b stands next to x.
    local function fang_board()
        card_unit("s", "player1", { 0, 1, 0 }, WATCHER, 30)
        card_unit("x", "player2", { 6, 1, 0 }, RAIDER, 30)
        card_unit("b", "player2", { 6, 1, 3 }, RAIDER, 30)
        activate("s")
        State.units.s.attachments = { "Fang of the Damned" }
        Combat._die_override = 15
        Combat._die_override_persist = true
        assert.is_true(Combat.validate_ranged_attack("s", "x").valid, "PRECONDITION: s can shoot x")
    end

    it("A12. Shifting Winds redirects Fang of the Damned's ranged attack: the new target is attacked", function()
        fang_board()
        State.players.player2.hand = { "Shifting Winds" }
        local res = nil
        local calls = 0
        Actions.use_fang("s", "x", "ranged", function(r)
            calls = calls + 1
            res = r
        end)
        local winds = 0
        drive(function(pd)
            if pd.type == "swift_reaction" and pd.context.window_type == "attack_declared" then
                winds = winds + 1
                return { card_name = "Shifting Winds", targets = { "b" } }
            end
            return nil
        end)
        assert.are.equal(1, winds)
        assert.are.equal(1, calls)
        assert.is_true(res.valid)
        assert.are.equal(30, State.units.x.health, "the declared target is untouched")
        assert.is_true(State.units.b.health < 30, "the redirect target took Fang's attack")
    end)

    it("A13. Fang: the bearer is gone while the declared window is open -- nothing fires, one hand-back", function()
        fang_board()
        State.players.player2.hand = { "Shifting Winds" }
        local res = nil
        local calls = 0
        Actions.use_fang("s", "x", "ranged", function(r)
            calls = calls + 1
            res = r
        end)
        assert.are.equal("swift_reaction", ptype(), "PRECONDITION: the declared window is open")
        assert.are.equal("attack_declared", State.pending_decision.context.window_type)
        local n = window_spy()
        State.units.s = nil
        State.resolve_decision(nil)
        drive(function()
            return nil
        end)
        assert.are.equal(1, calls)
        assert.is_true(res.cancelled == true, tostring(res.reason))
        assert.are.equal(30, State.units.x.health)
        assert.are.equal(0, n("after_attack_roll"), "no roll")
    end)

    it("A14. the Overwatch shot throws after the declared prompt: logged, the move hands back once", function()
        card_unit("m", "player1", { 0, 1, 0 }, RAIDER, 30)
        card_unit("h", "player2", { 1.6, 1, -2 }, WATCHER, 30)
        card_unit("ab", "player1", { -6, 1, -2 }, RAIDER, 30)
        activate("m")
        State.players.player1.hand = { "Rush of Salvation" }
        Combat._die_override = 15
        Combat._die_override_persist = true
        local prompted = 0
        Phases._action_move("m", { 0, 1, -2 })
        local seen = drive(function(pd)
            if pd.type == "overwatch" then
                return { overwatch = true }
            end
            if pd.type == "swift_reaction" and pd.context.window_type == "attack_declared" then
                prompted = prompted + 1
                -- the shot's own core throws once the seat passes
                stub(Actions, "_resolve_free_attack", function()
                    error("boom")
                end)
                return nil
            end
            return nil
        end)
        local s = table.concat(seen, ", ")
        assert.are.equal(1, prompted, s)
        assert.is_true(State.units.h.exhausted, s)
        assert.are.equal("action_choose_action@player1", seen[#seen], s)
        assert.is_nil(Phases._move_continuation)
        local logged = false
        for _, l in ipairs(said) do
            if type(l) == "string" and l:find("[Overwatch]", 1, true) and l:find("boom", 1, true) then
                logged = true
            end
        end
        assert.is_true(logged, table.concat(said, " || "))
    end)
end)

-- =========================================================================
-- B. Reaper's Edge against Everlasting Heart
-- =========================================================================

describe("S257 B -- Reaper's Edge kills an Everlasting Heart carrier: the initiative seat chooses", function()
    before_each(fresh)
    after_each(teardown)

    ---player1's Heart carrier, player2's Reaper's Edge killer.
    local function setup(initiative)
        card_unit("carrier", "player1", { 0, 1, 0 }, COLLECTOR)
        assert.is_true(EffectRegistry.equip_attachment("carrier", HEART, "heart_card", { reason = "play" }))
        State.units.carrier.relic_card_guid = "heart_card"
        card_unit("killer", "player2", { 2, 1, 0 }, RAIDER)
        assert.is_true(EffectRegistry.equip_attachment("killer", EDGE, "edge_card", { reason = "play" }))
        State.initiative = initiative
        State.active_player = "player2"
    end

    local defeats
    local function kill()
        defeats = {}
        Events.on("on_unit_defeated", function(d)
            defeats[#defeats + 1] = d
        end, { source_id = "s257_probe", priority = 9 })
        local completed = 0
        Combat.apply_damage_seq(
            { "carrier" },
            50,
            { source = "attack", source_unit_id = "killer" },
            "killer",
            function()
                completed = completed + 1
            end
        )
        return function()
            return completed
        end
    end

    local function is_heart()
        assert.is_nil(State.units.carrier)
        assert.are.equal(1, count_in(State.players.player1.hand, COLLECTOR), "to its owner's hand")
        assert.are.equal(0, count_in(State.players.player1.banish, COLLECTOR))
        assert.are.equal(0, count_in(State.players.player1.discard, COLLECTOR))
    end

    local function is_banish()
        assert.is_nil(State.units.carrier)
        assert.are.equal(1, count_in(State.players.player1.banish, COLLECTOR), "banished")
        assert.are.equal(0, count_in(State.players.player1.hand, COLLECTOR))
        assert.are.equal(0, count_in(State.players.player1.discard, COLLECTOR))
    end

    it("B1. the initiative seat is asked; 'banish' banishes the card, the rest of the defeat as ever", function()
        setup("player1")
        State.players.player1.mastery = 15
        local completed = kill()
        assert.are.equal("ability_choice", ptype())
        assert.are.equal("player1", powner(), "the initiative seat")
        local keys = {}
        for _, o in ipairs(State.pending_decision.context.options) do
            keys[#keys + 1] = o.key
        end
        assert.are.same({ "heart", "banish" }, keys)
        assert.are.equal(0, completed(), "the defeat waits on the choice")
        State.resolve_decision("banish")
        assert.are.equal(1, completed())
        is_banish()
        assert.are.equal(1, #defeats)
        assert.is_true(defeats[1].banished)
        assert.is_falsy(defeats[1].returns_to_hand)
        assert.are.equal(3, State.players.player2.mastery, "the cost, once")
        assert.are.equal(5, State.players.player1.mastery, "the relic penalty, once")
        assert.are.equal(1, count_in(State.relic_deck, HEART), "the relic goes back once")
    end)

    it("B2. 'heart' returns the card to its owner's hand", function()
        setup("player2")
        local completed = kill()
        assert.are.equal("ability_choice", ptype())
        assert.are.equal("player2", powner())
        State.resolve_decision("heart")
        assert.are.equal(1, completed())
        is_heart()
        assert.is_falsy(defeats[1].banished)
        assert.is_true(defeats[1].returns_to_hand)
    end)

    it("B3. a prompt that cannot be shown keeps the Heart, and the defeat finishes once", function()
        setup("player2")
        local completed = kill()
        assert.are.equal("ability_choice", ptype())
        local pd = State.pending_decision
        State.pending_decision = nil
        pd.on_refused()
        pd.on_refused()
        assert.are.equal(1, completed())
        is_heart()
        assert.are.equal(1, #defeats)
    end)

    it("B4. an answer naming neither keeps the Heart after the refusals, once", function()
        setup("player2")
        local completed = kill()
        for _ = 1, 10 do
            if ptype() ~= "ability_choice" then
                break
            end
            State.resolve_decision("nonsense")
        end
        assert.are.equal(1, completed())
        is_heart()
    end)

    it("B5. a bot seat holding the initiative that owns the Reaper's Edge unit banishes, unasked", function()
        setup("player2")
        State.bot_players = { player2 = true }
        local completed = kill()
        assert.are.equal(1, completed())
        assert.is_nil(ptype())
        is_banish()
    end)

    it("B6. a bot seat holding the initiative that owns the Heart carrier takes it back, unasked", function()
        setup("player1")
        State.bot_players = { player1 = true }
        local completed = kill()
        assert.are.equal(1, completed())
        assert.is_nil(ptype())
        is_heart()
    end)

    it("B7. the choice is said in chat", function()
        setup("player1")
        kill()
        State.resolve_decision("banish")
        local hit = false
        for _, l in ipairs(said) do
            if type(l) == "string" and l:find("Reaper's Edge", 1, true) and l:find("banished", 1, true) then
                hit = true
            end
        end
        assert.is_true(hit, table.concat(said, " || "))
    end)

    it("B8. a defeat with no continuation (the sync arm) keeps the Heart, unasked", function()
        setup("player1")
        State.units.carrier.health = 0
        Combat.process_defeat("carrier", "killer")
        assert.is_nil(ptype())
        is_heart()
    end)

    it("B10. a reload that loses the prompt: the unit is not mid-defeat, the sweep's defeat keeps the Heart", function()
        setup("player1")
        kill()
        assert.are.equal("ability_choice", ptype())
        assert.is_falsy(State.units.carrier._defeating, "not flagged: the sweep gives it an ordinary defeat")
        assert.is_true(State.units.carrier.health <= 0)
        -- what a reload does: the prompt and the module state are gone; flow.lua's sweep defeats it, killer unknown
        State.pending_decision = nil
        State._decision_queue = {}
        Combat.reset()
        local done = 0
        Combat.process_defeat("carrier", nil, function()
            done = done + 1
        end)
        assert.are.equal(1, done)
        is_heart()
    end)

    it("B11. a reload settles a 'banish' defeat, killer gone: banished, mastery and relic once", function()
        setup("player1")
        State.players.player1.mastery = 15
        -- what the save holds: the choice made, the defeat started, then suspended on a later prompt
        local u = State.units.carrier
        u.health = 0
        u._heart_choice = "banish"
        u._reaper_by = "player2"
        Combat.reset()
        local done = 0
        Combat.process_defeat("carrier", nil, function()
            done = done + 1
        end, { reload_settle = true })
        assert.are.equal(1, done)
        is_banish()
        assert.are.equal(3, State.players.player2.mastery, "the cost, once")
        assert.are.equal(5, State.players.player1.mastery, "the relic penalty, once")
        assert.are.equal(1, count_in(State.relic_deck, HEART), "the relic goes back once")
    end)

    it("B12. a second defeat call while the question is open: one question, one defeat", function()
        setup("player2")
        local completed = kill()
        assert.are.equal("ability_choice", ptype())
        local again = 0
        Combat.process_defeat("carrier", "killer", function()
            again = again + 1
        end)
        assert.are.equal(1, again, "the re-entry hands back at once")
        assert.are.equal(0, #(State._decision_queue or {}), "no second question queued")
        State.resolve_decision("heart")
        assert.is_nil(ptype())
        assert.are.equal(1, completed())
        assert.are.equal(1, #defeats)
        is_heart()
    end)

    it("B13. a question that throws while being raised keeps the Heart; the defeat finishes once", function()
        setup("player2")
        stub(Templates, "ability_choice", function()
            error("no panel")
        end)
        local completed = kill()
        assert.are.equal(1, completed())
        assert.are.equal(1, #defeats)
        is_heart()
    end)

    it("B14. killed by its own side's Reaper's Edge bearer: no question, the Heart returns it", function()
        setup("player2")
        card_unit("own", "player1", { -2, 1, 0 }, RAIDER)
        assert.is_true(EffectRegistry.equip_attachment("own", EDGE, "edge2_card", { reason = "play" }))
        defeats = {}
        Events.on("on_unit_defeated", function(d)
            defeats[#defeats + 1] = d
        end, { source_id = "s257_probe", priority = 9 })
        local completed = 0
        Combat.apply_damage_seq({ "carrier" }, 50, { source = "attack", source_unit_id = "own" }, "own", function()
            completed = completed + 1
        end)
        assert.is_nil(ptype(), "Reaper's Edge names enemies: nothing to choose")
        assert.are.equal(1, completed)
        is_heart()
    end)

    it("B9. not a Reaper's Edge kill: no prompt (control)", function()
        setup("player1")
        EffectRegistry.unequip_attachment("killer", EDGE, nil, { reason = "transfer" })
        local completed = kill()
        assert.are.equal(1, completed())
        assert.is_nil(ptype())
        is_heart()
    end)
end)

-- =========================================================================
-- C. Entrap the Mind
-- =========================================================================

describe("S257 C -- Entrap the Mind: no free hits from the real owner; the caster gets the mastery", function()
    before_each(fresh)
    after_each(teardown)

    ---Red's caster unit c1 is active and has taken Blue's t (a Revenant: no Nimble); Blue's e2 stands engaged with t.
    local function control(t_card)
        card_unit("c1", "player1", { 20, 1, 20 }, RAIDER, 30)
        card_unit("t", "player2", { 0, 1, 0 }, t_card or REVENANT, 30)
        card_unit("e2", "player2", { 1.6, 1, 0 }, RAIDER, 30)
        activate("c1")
        assert.is_true(Legacies.resolve_entrap_the_mind("player1", "t"))
        assert.are.equal("player1", State.units.t.owner, "PRECONDITION: controlled")
        assert.are.equal("player2", State.units.t._entrapped_true_owner)
        Engagement.update()
        assert.is_true(Engagement.is_engaged_with("t", "e2"), "PRECONDITION: t and e2 are engaged now")
    end

    it("C1. the real owner's unit gets no free hit when the controlled unit moves away", function()
        control()
        assert.are.same({}, Engagement.get_retaliators("t", "move"))
        assert.are.same({}, Engagement.get_retaliators("t", "ranged_attack"))
        assert.are.same({}, Engagement.get_retaliators("t", "charge"))
    end)

    it("C2. a granted move away from the real owner's unit draws no swing", function()
        control()
        Combat._die_override = 15
        Combat._die_override_persist = true
        local swings = 0
        local real_r = Combat.resolve_retaliation
        stub(Combat, "resolve_retaliation", function(...)
            swings = swings + 1
            return real_r(...)
        end)
        local entry = nil
        for _, g in ipairs(State.current_activation.granted_actions) do
            if g.unit_id == "t" then
                entry = g
            end
        end
        assert.is_table(entry, "PRECONDITION: the Entrap grant")
        local res = nil
        Actions.execute_granted_ap_action("t", "move", { destination = { -3, 1, 0 } }, function(r)
            res = r
        end)
        drive(function()
            return nil
        end)
        assert.is_table(res)
        assert.is_true(res.valid ~= false, tostring(res.reason))
        assert.are.equal(-3, (Movement.xyz(State.units.t.position)), "the move happened")
        assert.are.equal(0, swings)
        assert.are.equal(30, State.units.t.health)
    end)

    it("C3. control: back with its owner, an enemy's unit still gets its free hit", function()
        control()
        card_unit("r1", "player1", { -1.6, 1, 0 }, RAIDER, 30)
        State.units.t.owner = "player2"
        State.units.t._entrapped_true_owner = nil
        Engagement.update()
        assert.are.same({ "r1" }, Engagement.get_retaliators("t", "move"))
    end)

    it("C4. defeated while controlled: the caster gains the mastery, the real owner nothing", function()
        control(COLLECTOR)
        State.units.t.health = 0
        local done = 0
        Combat.process_defeat("t", nil, function()
            done = done + 1
        end)
        assert.are.equal(1, done)
        assert.is_nil(State.units.t)
        assert.are.equal(3, State.players.player1.mastery, "the caster")
        assert.are.equal(0, State.players.player2.mastery, "the real owner gains nothing")
    end)

    it("C5. defeated while controlled with a relic: the real owner (the card's owner) pays the -10", function()
        control(COLLECTOR)
        assert.is_true(EffectRegistry.equip_attachment("t", "Guardian's Aegis", "aegis_card", { reason = "play" }))
        State.units.t.relic_card_guid = "aegis_card"
        State.players.player1.mastery = 20
        State.players.player2.mastery = 20
        State.units.t.health = 0
        Combat.process_defeat("t", nil, function() end)
        assert.are.equal(23, State.players.player1.mastery, "the caster: +3, no penalty")
        assert.are.equal(10, State.players.player2.mastery, "the owner: -10, no award")
    end)

    it("C6. an Entrapped Heart carrier's chat line names its real owner; the caster gains", function()
        control(COLLECTOR)
        State.players.player1.color = "Red"
        State.players.player2.color = "Blue"
        assert.is_true(EffectRegistry.equip_attachment("t", HEART, "heart_card", { reason = "play" }))
        State.units.t.relic_card_guid = "heart_card"
        State.units.t.health = 0
        Combat.process_defeat("t", nil, function() end)
        local line = nil
        for _, l in ipairs(said) do
            if type(l) == "string" and l:find("[Everlasting Heart]", 1, true) then
                line = l
            end
        end
        assert.is_string(line, table.concat(said, " || "))
        assert.is_truthy(line:find("Blue " .. COLLECTOR, 1, true), line)
        assert.is_truthy(line:find("Red gains", 1, true), line)
        assert.are.equal(1, count_in(State.players.player2.hand, COLLECTOR), "to its real owner's hand")
    end)
end)
