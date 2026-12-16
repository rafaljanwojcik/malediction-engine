-- S258 (owner ruling, 2026-12-16): "any attack is an attack regardless if its granted".
--
-- The two legacy attacks that built their own roll now open the defender's three attack windows, in a normal
-- attack's order: `attack_declared` (Rush of Salvation, Shifting Winds), `after_attack_roll` (Brewing Fate,
-- Fortune's Favor) and `hit_scored` (Disembody).
--
--   D  Divine Retribution: "Whenever you fully prevent the damage that would be dealt by an enemy attack against
--      an ally you own, that ally may perform an attack against that enemy." One attack.
--   T  Tempest Scepter: "Whenever this unit performs a ranged attack, it resolves a free ranged attack against
--      each unit through which line of sight was traced." One free ranged attack PER path unit, so one set of
--      windows per path unit.
--
-- Every fixture unit is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local RAIDER = "Boneclaw Raider" -- acc 2, def 12, melee
local WATCHER = "Arcane Sentinel" -- Overwatch, RNG 10
local ARSONIST = "Sek'Takar, Scarred Arsonist" -- rng 8
local PRISTINE_EVENTS = Events.snapshot()

local saved = {}
local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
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

local function ptype()
    return State.pending_decision and State.pending_decision.type or nil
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
    stub(_G, "printToAll", function() end)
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
    return table.concat(seen, ", ")
end

---Spy on every attack window (the call goes through). `on_open(window, ctx)` runs first when given.
local function window_spy(on_open)
    local calls = {}
    local real = SpellsSwift.check_timing_window
    stub(SpellsSwift, "check_timing_window", function(window_type, ctx, ...)
        calls[#calls + 1] = {
            window = window_type,
            attacker_id = ctx and ctx.attacker_id,
            target_id = ctx and ctx.target_id,
        }
        if on_open then
            on_open(window_type, ctx)
        end
        return real(window_type, ctx, ...)
    end)
    return function(window_type, attacker_id, target_id)
        local n = 0
        for _, c in ipairs(calls) do
            if
                c.window == window_type
                and (attacker_id == nil or c.attacker_id == attacker_id)
                and (target_id == nil or c.target_id == target_id)
            then
                n = n + 1
            end
        end
        return n
    end
end

---The window a swift prompt answers, and the defender it names.
local function window_of(pd)
    if pd.type ~= "swift_reaction" then
        return nil, nil
    end
    local tc = pd.context and pd.context.trigger_context or {}
    return pd.context.window_type, tc.target_id
end

---A die where ACC -3 changes the result class of `atk` against `def` (a precondition, not a guess).
local function die_where_minus3_changes(atk, def, attack_type)
    for d = 2, 19 do
        local plain = Combat.resolve_attack(atk, def, attack_type, d, { preview = true })
        local minus = Combat.resolve_attack(atk, def, attack_type, d, { preview = true, acc_bonus = -3 })
        if plain.result_type ~= minus.result_type and plain.damage ~= minus.damage then
            return d, plain, minus
        end
    end
    error("PRECONDITION: no die where -3 ACC changes the result")
end

-- =========================================================================
-- D. Divine Retribution
-- =========================================================================

describe("S258 D -- Divine Retribution's attack opens the attack windows", function()
    before_each(fresh)
    after_each(teardown)

    ---Red holds Divine Retribution; Blue's `en` attacked Red's `al` and the damage was fully prevented.
    ---Returns the hand-back counter (the outer attack's continuation drain).
    local function prevented(al_card, al_pos, en_pos)
        Legacies.register("player1", "Divine Retribution")
        card_unit("al", "player1", al_pos or { 0, 1, 0 }, al_card or RAIDER, 30)
        card_unit("en", "player2", en_pos or { 1.6, 1, 0 }, RAIDER, 30)
        activate("en")
        local done = { n = 0 }
        local payload = {
            target_id = "al",
            original_amount = 4,
            source = "attack",
            source_unit_id = "en",
            continuations = {},
        }
        Events.fire("on_damage_prevented", payload)
        assert.are.equal(1, #payload.continuations, "PRECONDITION: Divine Retribution queued its reaction")
        payload.continuations[1](function()
            done.n = done.n + 1
        end)
        assert.are.equal("divine_retribution", ptype(), "PRECONDITION: the offer is up")
        return done
    end

    local function yes_then(fn)
        return function(pd)
            if pd.type == "divine_retribution" then
                return { attack = true }
            end
            if fn then
                return fn(pd)
            end
            return nil
        end
    end

    it("D1. the attack opens attack_declared, after_attack_roll and hit_scored once each; one hand-back", function()
        Combat._die_override = 19
        Combat._die_override_persist = true
        local n = window_spy()
        local done = prevented()
        local s = drive(yes_then())
        assert.are.equal(1, n("attack_declared", "al", "en"), s)
        assert.are.equal(1, n("after_attack_roll", "al", "en"), s)
        assert.are.equal(1, n("hit_scored", "al", "en"), s)
        assert.is_true(State.units.en.health < 30, "the attack landed: " .. s)
        assert.are.equal(1, done.n, s)
    end)

    it(
        "D2. Rush of Salvation answers it: the absorber takes the attack, the enemy is untouched; one hand-back",
        function()
            Combat._die_override = 19
            Combat._die_override_persist = true
            local done = prevented()
            card_unit("ab", "player2", { 6, 1, 0 }, RAIDER, 30)
            State.players.player2.hand = { "Rush of Salvation" }
            local rushed = 0
            local s = drive(yes_then(function(pd)
                local w = window_of(pd)
                if w == "attack_declared" then
                    rushed = rushed + 1
                    return { card_name = "Rush of Salvation", targets = { "ab", { 3.2, 1, 0 } } }
                end
                return nil
            end))
            assert.are.equal(1, rushed, s)
            assert.are.equal(30, State.units.en.health, "the defender is untouched: " .. s)
            assert.is_true(State.units.ab.health < 30, "the absorber took it: " .. s)
            assert.are.equal(1, done.n, s)
        end
    )

    it("D3. a ranged Divine Retribution attack: Shifting Winds redirects it to another unit; one hand-back", function()
        Combat._die_override = 19
        Combat._die_override_persist = true
        local done = prevented(WATCHER, { 0, 1, 0 }, { 6, 1, 0 })
        card_unit("t2", "player2", { 6, 1, 4 }, RAIDER, 30)
        assert.is_false(Combat.validate_melee_attack("al", "en").valid, "PRECONDITION: a ranged attack")
        State.players.player2.hand = { "Shifting Winds" }
        local winds = 0
        local s = drive(yes_then(function(pd)
            local w = window_of(pd)
            if w == "attack_declared" then
                winds = winds + 1
                return { card_name = "Shifting Winds", targets = { "t2" } }
            end
            return nil
        end))
        assert.are.equal(1, winds, s)
        assert.are.equal(30, State.units.en.health, "the declared target is untouched: " .. s)
        assert.is_true(State.units.t2.health < 30, "the redirect target was attacked: " .. s)
        assert.are.equal(1, done.n, s)
    end)

    it("D3b. a melee Divine Retribution attack: Shifting Winds is not offered", function()
        Combat._die_override = 19
        Combat._die_override_persist = true
        local done = prevented()
        card_unit("t2", "player2", { 1.6, 1, 4 }, RAIDER, 30)
        State.players.player2.hand = { "Shifting Winds" }
        local asked = 0
        local s = drive(yes_then(function(pd)
            if pd.type == "swift_reaction" then
                asked = asked + 1
            end
            return nil
        end))
        assert.are.equal(0, asked, s)
        assert.is_true(State.units.en.health < 30, s)
        assert.are.equal(1, done.n, s)
    end)

    it("D4. Brewing Fate after the attack roll changes the outcome", function()
        card_unit("al", "player1", { 0, 1, 0 }, RAIDER, 30)
        card_unit("en", "player2", { 1.6, 1, 0 }, RAIDER, 30)
        local d, _, minus = die_where_minus3_changes("al", "en", "melee")
        State.units.al = nil
        State.units.en = nil
        Combat._die_override = d
        Combat._die_override_persist = true
        local done = prevented()
        State.players.player2.hand = { "Brewing Fate" }
        local brewed = 0
        local s = drive(yes_then(function(pd)
            local w = window_of(pd)
            if w == "after_attack_roll" then
                brewed = brewed + 1
                return { card_name = "Brewing Fate", targets = { "minus" } }
            end
            return nil
        end))
        assert.are.equal(1, brewed, s)
        assert.are.equal(30 - (minus.damage or 0), State.units.en.health, "the -3 ACC result landed: " .. s)
        assert.are.equal(1, done.n, s)
    end)

    it("D5. Disembody on the hit: it lands as a graze", function()
        Combat._die_override = 19
        Combat._die_override_persist = true
        local done = prevented()
        State.players.player2.hand = { "Disembody" }
        local graze = Combat.resolve_attack("al", "en", "melee", 19, { preview = true })
        assert.are.equal("hit", graze.result_type, "PRECONDITION: a 19 is a hit")
        local ctx = { attack_type = "melee", attacker_id = "al", defender_id = "en" }
        local graze_dmg = Combat.effective_stat("al", "pow_graze", ctx) + Combat.effective_stat("al", "pow_mod", ctx)
        local asked = 0
        local s = drive(yes_then(function(pd)
            local w = window_of(pd)
            if w == "hit_scored" then
                asked = asked + 1
                return { card_name = "Disembody" }
            end
            return nil
        end))
        assert.are.equal(1, asked, s)
        assert.are.equal(30 - graze_dmg, State.units.en.health, s)
        assert.are.equal(1, done.n, s)
    end)

    it("D6. the ally is gone while the declared window is open: no attack, one hand-back", function()
        Combat._die_override = 19
        Combat._die_override_persist = true
        local done = prevented()
        card_unit("ab", "player2", { 6, 1, 0 }, RAIDER, 30)
        State.players.player2.hand = { "Rush of Salvation" }
        local n = window_spy()
        local s = drive(yes_then(function(pd)
            local w = window_of(pd)
            if w == "attack_declared" then
                State.units.al = nil
                return nil
            end
            return nil
        end))
        assert.are.equal(1, n("attack_declared", "al"), s)
        assert.are.equal(0, n("after_attack_roll", "al"), "no roll: " .. s)
        assert.are.equal(30, State.units.en.health, s)
        assert.are.equal(1, done.n, s)
    end)

    it("D7. the enemy is gone while the declared window is open: no attack, one hand-back", function()
        Combat._die_override = 19
        Combat._die_override_persist = true
        local n = window_spy(function(w)
            if w == "attack_declared" then
                State.units.en = nil
            end
        end)
        local done = prevented()
        local s = drive(yes_then())
        assert.are.equal(1, n("attack_declared", "al"), s)
        assert.are.equal(0, n("after_attack_roll", "al"), "no roll: " .. s)
        assert.are.equal(1, done.n, s)
    end)

    it("D8. a redirect target that is gone: the attack stays on the enemy; one hand-back", function()
        Combat._die_override = 19
        Combat._die_override_persist = true
        window_spy(function(w, ctx)
            if w == "attack_declared" then
                ctx.new_target_id = "ghost"
            end
        end)
        local done = prevented()
        local s = drive(yes_then())
        assert.is_true(State.units.en.health < 30, s)
        assert.are.equal(1, done.n, s)
    end)

    it("D9. an absorber that is gone when the window closes: the enemy takes the attack; one hand-back", function()
        Combat._die_override = 19
        Combat._die_override_persist = true
        window_spy(function(w, ctx)
            if w == "attack_declared" then
                ctx.damage_absorber_id = "ghost"
                ctx.absorb_for_id = "en"
            end
        end)
        local done = prevented()
        local s = drive(yes_then())
        assert.is_true(State.units.en.health < 30, s)
        assert.are.equal(1, done.n, s)
    end)

    it("D10. the enemy dies to the attack after Rush is declined: one hand-back, no further prompt", function()
        Legacies.register("player1", "Divine Retribution")
        card_unit("al", "player1", { 0, 1, 0 }, RAIDER, 30)
        card_unit("en", "player2", { 1.6, 1, 0 }, RAIDER, 1)
        activate("en")
        Combat._die_override = 19
        Combat._die_override_persist = true
        card_unit("ab", "player2", { 6, 1, 0 }, RAIDER, 30)
        State.players.player2.hand = { "Rush of Salvation" }
        local payload = { target_id = "al", source = "attack", source_unit_id = "en", continuations = {} }
        Events.fire("on_damage_prevented", payload)
        local done = 0
        payload.continuations[1](function()
            done = done + 1
        end)
        local s = drive(yes_then())
        assert.is_nil(State.units.en, s)
        assert.are.equal(1, done, s)
    end)
end)

-- =========================================================================
-- T. Tempest Scepter
-- =========================================================================

describe("S258 T -- each Tempest Scepter path attack opens the attack windows", function()
    before_each(fresh)
    after_each(teardown)

    ---Red's pb (Tempest Scepter) shoots Blue's en at 8"; Blue's mid stands on the line at 4".
    local function board(mids)
        card_unit("pb", "player1", { 0, 1, 0 }, ARSONIST, 30)
        for id, x in pairs(mids or { mid = 4 }) do
            card_unit(id, "player2", { x, 1, 0 }, RAIDER, 30)
        end
        card_unit("en", "player2", { 8, 1, 0 }, RAIDER, 30)
        local ok, why = EffectRegistry.equip_attachment("pb", "Tempest Scepter")
        assert(ok, tostring(why))
        activate("pb")
        assert.is_true(Combat.validate_ranged_attack("pb", "en").valid, "PRECONDITION: pb can shoot en")
    end

    local function shoot()
        local calls = { n = 0 }
        Actions.perform_attack("pb", "en", "ranged", function(r)
            calls.n = calls.n + 1
            calls.res = r
        end)
        return calls
    end

    it("T1. one path unit: each window opens once for the path attack; one hand-back", function()
        Combat._die_override = 19
        Combat._die_override_persist = true
        board()
        local n = window_spy()
        local calls = shoot()
        local s = drive(function()
            return nil
        end)
        assert.are.equal(1, n("attack_declared", "pb", "mid"), s)
        assert.are.equal(1, n("after_attack_roll", "pb", "mid"), s)
        assert.are.equal(1, n("hit_scored", "pb", "mid"), s)
        assert.are.equal(1, n("attack_declared", "pb", "en"), "the main attack's own window: " .. s)
        assert.is_true(State.units.mid.health < 30, s)
        assert.are.equal(1, calls.n, s)
    end)

    it("T2. two path units: one declared window per path unit", function()
        Combat._die_override = 19
        Combat._die_override_persist = true
        board({ m1 = 3, m2 = 5.5 })
        local n = window_spy()
        local calls = shoot()
        local s = drive(function()
            return nil
        end)
        assert.are.equal(1, n("attack_declared", "pb", "m1"), s)
        assert.are.equal(1, n("attack_declared", "pb", "m2"), s)
        assert.are.equal(3, n("attack_declared", "pb"), s)
        assert.are.equal(1, calls.n, s)
    end)

    it("T3. Rush of Salvation answers a path attack: the absorber takes it, the path unit is untouched", function()
        Combat._die_override = 19
        Combat._die_override_persist = true
        board()
        card_unit("ab", "player2", { 4, 1, 8 }, RAIDER, 30)
        State.players.player2.hand = { "Rush of Salvation" }
        local rushed = 0
        local calls = shoot()
        local s = drive(function(pd)
            local w, tid = window_of(pd)
            if w == "attack_declared" and tid == "mid" then
                rushed = rushed + 1
                return { card_name = "Rush of Salvation", targets = { "ab", { 4, 1, 1.6 } } }
            end
            return nil
        end)
        assert.are.equal(1, rushed, s)
        assert.are.equal(30, State.units.mid.health, "the path unit is untouched: " .. s)
        assert.is_true(State.units.ab.health < 30, "the absorber took the path attack: " .. s)
        assert.are.equal(1, calls.n, s)
    end)

    it("T4. Shifting Winds redirects a path attack to a unit off the line", function()
        Combat._die_override = 19
        Combat._die_override_persist = true
        board()
        card_unit("side", "player2", { 4, 1, 4 }, RAIDER, 30)
        State.players.player2.hand = { "Shifting Winds" }
        local winds = 0
        local calls = shoot()
        local s = drive(function(pd)
            local w, tid = window_of(pd)
            if w == "attack_declared" and tid == "mid" then
                winds = winds + 1
                return { card_name = "Shifting Winds", targets = { "side" } }
            end
            return nil
        end)
        assert.are.equal(1, winds, s)
        assert.are.equal(30, State.units.mid.health, "the path unit is untouched: " .. s)
        assert.is_true(State.units.side.health < 30, "the redirect target was attacked: " .. s)
        assert.are.equal(1, calls.n, s)
    end)

    it("T5. Brewing Fate on a path attack's roll changes its outcome", function()
        card_unit("pb", "player1", { 0, 1, 0 }, ARSONIST, 30)
        card_unit("mid", "player2", { 4, 1, 0 }, RAIDER, 30)
        local d, _, minus = die_where_minus3_changes("pb", "mid", "ranged")
        State.units.pb = nil
        State.units.mid = nil
        Combat._die_override = d
        Combat._die_override_persist = true
        board()
        State.players.player2.hand = { "Brewing Fate" }
        local brewed = 0
        local calls = shoot()
        local s = drive(function(pd)
            local w, tid = window_of(pd)
            if w == "after_attack_roll" and tid == "mid" then
                brewed = brewed + 1
                return { card_name = "Brewing Fate", targets = { "minus" } }
            end
            return nil
        end)
        assert.are.equal(1, brewed, s)
        assert.are.equal(30 - (minus.damage or 0), State.units.mid.health, s)
        assert.are.equal(1, calls.n, s)
    end)

    it("T6. Disembody on a path attack's hit: it lands as a graze", function()
        Combat._die_override = 19
        Combat._die_override_persist = true
        board()
        State.players.player2.hand = { "Disembody" }
        assert.are.equal("hit", Combat.resolve_attack("pb", "mid", "ranged", 19, { preview = true }).result_type)
        local ctx = { attack_type = "ranged", attacker_id = "pb", defender_id = "mid" }
        local graze_dmg = Combat.effective_stat("pb", "pow_graze", ctx) + Combat.effective_stat("pb", "pow_mod", ctx)
        local asked = 0
        local calls = shoot()
        local s = drive(function(pd)
            local w, tid = window_of(pd)
            if w == "hit_scored" and tid == "mid" then
                asked = asked + 1
                return { card_name = "Disembody" }
            end
            return nil
        end)
        assert.are.equal(1, asked, s)
        assert.are.equal(30 - graze_dmg, State.units.mid.health, s)
        assert.are.equal(1, calls.n, s)
    end)

    it("T7. a path unit gone while its declared window is open: the next path unit is still attacked", function()
        Combat._die_override = 19
        Combat._die_override_persist = true
        board({ m1 = 3, m2 = 5.5 })
        -- the path order is not fixed: the first path unit whose window opens is the one removed
        local gone, other = nil, nil
        local n = window_spy(function(w, ctx)
            if w == "attack_declared" and not gone and (ctx.target_id == "m1" or ctx.target_id == "m2") then
                gone = ctx.target_id
                other = (gone == "m1") and "m2" or "m1"
                State.units[gone] = nil
            end
        end)
        local calls = shoot()
        local s = drive(function()
            return nil
        end)
        assert.is_not_nil(gone, s)
        assert.are.equal(0, n("after_attack_roll", "pb", gone), "no roll on the gone unit: " .. s)
        assert.is_true(State.units[other].health < 30, s)
        assert.are.equal(1, calls.n, s)
    end)

    it("T8. the bearer gone during a path window: the rest of the path is skipped; one hand-back", function()
        Combat._die_override = 19
        Combat._die_override_persist = true
        board({ m1 = 3, m2 = 5.5 })
        local n = window_spy(function(w, ctx)
            if w == "attack_declared" and (ctx.target_id == "m1" or ctx.target_id == "m2") then
                State.units.pb = nil
            end
        end)
        local calls = shoot()
        local s = drive(function()
            return nil
        end)
        assert.are.equal(1, n("attack_declared", nil, "m1") + n("attack_declared", nil, "m2"), "one path window: " .. s)
        assert.are.equal(30, State.units.m1.health, s)
        assert.are.equal(30, State.units.m2.health, s)
        assert.are.equal(1, calls.n, s)
    end)

    it("T9. a redirect target gone at the window's close: the path attack stays on the path unit", function()
        Combat._die_override = 19
        Combat._die_override_persist = true
        board()
        window_spy(function(w, ctx)
            if w == "attack_declared" and ctx.target_id == "mid" then
                ctx.new_target_id = "ghost"
            end
        end)
        local calls = shoot()
        local s = drive(function()
            return nil
        end)
        assert.is_true(State.units.mid.health < 30, s)
        assert.are.equal(1, calls.n, s)
    end)
end)
