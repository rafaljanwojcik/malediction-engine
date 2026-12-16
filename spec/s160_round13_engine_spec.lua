-- S160 (agent bridge fix round 13, the engine half; scripts/cache/bridge_games/review10a..d.md,
-- docs/progress/phase_4i.md).
--
--   T2  the attack reaction windows (attack_declared / after_attack_roll / hit_scored) open for a retaliation, a
--       free hit, a free attack and a granted attack too, not only inside Actions.perform_attack (review10a)
--   W1  Cursed Resolve: a played spell reaching the discard is not "discarding a card" (S236: a cancelled one
--       is) (review10c,
--       delegated ruling 25)
--   W2  a grant channel played outside the caster's own activation (Chaotic Impulse) is driven at once for the
--       caster's unit, not parked on the enemy's activation (review10c)
--   R26 an enemy controlled through Entrap the Mind is "an ally", not one "you own" (FAQ; delegated ruling 26)
--   X6  the attachment swap at deployment is in the answer list a remote seat's options are built from (review10d)
--   X7  the Overwatch holder's prompt carries the shot's facts (review10d)
--   T1  two-seat console: one mulligan placeholder per seat for the whole phase (review10a)
--
-- Every fixture unit is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local RAIDER = "Boneclaw Raider"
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
    State.current_phase = "action"
    State.round = 2
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.remote_players = {}
    State.players.player1.hand = {}
    State.players.player2.hand = {}
    State.players.player1.echo = 20
    State.players.player2.echo = 20
    UI_Decision.hide()
    stub(_G, "printToAll", function() end)
    stub(_G, "broadcastToAll", function() end)
    stub(Bridge, "show_spell_target_buttons", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
    stub(Bridge, "show_movement_range", function() end)
end

local function teardown()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    State.bot_players = {}
    State.remote_players = {}
    State.pending_decision = nil
    State._decision_queue = {}
    Combat._die_override = nil
    Combat._die_override_persist = false
    _tts_mock.restore()
end

-- =========================================================================
-- T2. The attack reaction windows for every attack
-- =========================================================================

describe("S160 T2 -- the attack reaction windows open for retaliations, free and granted attacks", function()
    before_each(fresh)
    after_each(teardown)

    ---Red's Raider `a1` is active; Blue's Raider `r2` stands nearby. Red holds Disembody.
    local function board()
        card_unit("a1", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("r2", "player2", { 1.6, 1, 0 }, RAIDER)
        card_unit("far", "player2", { 20, 1, 20 }, RAIDER)
        activate("a1")
        State.players.player1.hand = { "Disembody" }
        State.players.player1.echo = 10
        -- a natural 19: a hit against a Raider's DEF, never a critical
        Combat._die_override = 19
        Combat._die_override_persist = true
    end

    local function graze_of(uid)
        local ctx = { attack_type = "melee", attacker_id = uid, retaliation = true }
        return Combat.effective_stat(uid, "pow_graze", ctx) + Combat.effective_stat(uid, "pow_mod", ctx)
    end

    it("T2a. a free hit's hit on Red's unit offers Red Disembody, and taking it lands a graze", function()
        board()
        local hp0 = State.units.a1.health
        local done = 0
        Combat.resolve_retaliation("r2", "a1", function()
            done = done + 1
        end, "free_hit")
        -- catches: no hit_scored window in Combat.resolve_retaliation (review10a T2)
        assert.are.equal("swift_reaction", ptype())
        assert.are.equal("player1", powner())
        assert.are.equal("hit_scored", State.pending_decision.context.window_type)
        assert.are.equal(0, done, "the free hit waits on the window")
        State.resolve_decision({ card_name = "Disembody" })
        assert.are.equal(1, done)
        assert.are.equal(hp0 - graze_of("r2"), State.units.a1.health, "the hit became a graze")
        assert.are.equal(0, #State.players.player1.hand, "Disembody was played")
    end)

    it("T2b. declined, the free hit lands its full hit damage", function()
        board()
        local hp0 = State.units.a1.health
        local done = 0
        Combat.resolve_retaliation("r2", "a1", function()
            done = done + 1
        end, "free_hit")
        assert.are.equal("swift_reaction", ptype())
        State.resolve_decision(nil)
        assert.are.equal(1, done)
        local ctx = { attack_type = "melee", attacker_id = "r2", retaliation = true }
        local hit = Combat.effective_stat("r2", "pow_hit", ctx) + Combat.effective_stat("r2", "pow_mod", ctx)
        assert.are.equal(hp0 - hit, State.units.a1.health)
        assert.are.equal(1, #State.players.player1.hand, "the card stays in hand")
    end)

    it("T2c. with no castable swift the retaliation runs straight through (no prompt)", function()
        board()
        State.players.player1.hand = {}
        local done = 0
        Combat.resolve_retaliation("r2", "a1", function()
            done = done + 1
        end, "retaliation")
        assert.is_nil(ptype())
        assert.are.equal(1, done)
    end)

    it("T2d. a granted attack (Valorous Command's door) on Red's unit offers Red Disembody", function()
        board()
        -- Blue's r2 attacks through a free-attack grant during Red's activation (the door is the same for every
        -- granted attack: Battle Cry, Valorous Command, Dreadful Command, Arcane Mirroring)
        table.insert(State.current_activation.granted_actions, { unit_id = "r2", action = "attack" })
        local res = nil
        Actions.execute_granted_attack("r2", "a1", "melee", function(r)
            res = r
        end)
        -- catches: no hit_scored window in Actions._resolve_free_attack
        assert.are.equal("swift_reaction", ptype())
        assert.are.equal("hit_scored", State.pending_decision.context.window_type)
        State.resolve_decision({ card_name = "Disembody" })
        assert.is_table(res)
        assert.are.equal("graze", res.result_type)
    end)

    it("T2e. a granted-AP attack (Adrenaline Rush's door) on Red's unit offers Red Disembody", function()
        board()
        table.insert(State.current_activation.granted_actions, { unit_id = "r2", action = "ap_action", ap_budget = 1 })
        local res = nil
        Actions.execute_granted_ap_action("r2", "attack", { target_id = "a1", attack_type = "melee" }, function(r)
            res = r
        end)
        -- catches: no hit_scored window in the granted action attack
        assert.are.equal("swift_reaction", ptype())
        assert.are.equal("hit_scored", State.pending_decision.context.window_type)
        State.resolve_decision({ card_name = "Disembody" })
        assert.is_table(res)
        assert.are.equal("graze", res.result_type)
    end)

    it("T2f. Brewing Fate is offered after a retaliation's roll, and its -3 ACC is read by the roll", function()
        board()
        State.players.player1.hand = { "Brewing Fate" }
        local seen = nil
        Combat.resolve_retaliation("r2", "a1", function(r)
            seen = r
        end, "retaliation")
        -- catches: no after_attack_roll window in Combat.resolve_retaliation (R-5's "no window")
        assert.are.equal("swift_reaction", ptype())
        assert.are.equal("after_attack_roll", State.pending_decision.context.window_type)
        State.resolve_decision({ card_name = "Brewing Fate", targets = { "minus" } })
        assert.is_table(seen)
        local plain = Combat.resolve_attack("r2", "a1", "melee", 19, { preview = true, retaliation = true })
        assert.are.equal(plain.acc - 3, seen.acc, "the -3 ACC reached the retaliation's roll")
    end)

    it("T2g. Actions.apply_attack_damage: a Rush of Salvation absorber takes the whole figure", function()
        board()
        card_unit("m2", "player1", { -1.6, 1, 0 }, RAIDER)
        local hp_a, hp_m = State.units.a1.health, State.units.m2.health
        local got = nil
        Actions.apply_attack_damage("r2", "a1", "m2", { damage = 3, result_type = "hit" }, {
            source = "attack",
            source_unit_id = "r2",
            source_context = { attack_result = "hit" },
        }, function(abs_def)
            got = abs_def
        end)
        assert.are.equal(false, got)
        assert.are.equal(hp_a, State.units.a1.health, "the defender takes nothing")
        assert.are.equal(hp_m - 3, State.units.m2.health, "the absorber takes all of it")
    end)
end)

-- =========================================================================
-- W1. Cursed Resolve
-- =========================================================================

describe("S160 W1 -- Cursed Resolve pays only for a discard an effect orders", function()
    before_each(function()
        fresh()
        Legacies.register("player1", "Cursed Resolve")
    end)
    after_each(teardown)

    -- the discard event's sources, classified (docs/progress/phase_4i.md)
    local ORDERED = {
        "discard_from_hand",
        "enforce_balance",
        "drown_in_oblivion",
        "Jinx",
        "salvage",
        "molechs_augury",
        "chaotic_impulse",
    }
    local PLAYED = { "spell_played", "reactive_swift" }

    for _, src in ipairs(ORDERED) do
        it("W1a. an ordered discard (" .. src .. ") gains 2 echo", function()
            State.players.player1.echo = 4
            Events.fire("on_card_discarded", { player_key = "player1", card_name = "X", source = src })
            assert.are.equal(6, State.players.player1.echo)
        end)
    end

    for _, src in ipairs(PLAYED) do
        -- S236 (owner's ruling 2026-12-12): a RESOLVED played spell; a cancelled one now pays (spec/s236 C1-C5)
        it("W1b. a played spell that resolved reaching the pile (" .. src .. ") gains nothing", function()
            State.players.player1.echo = 4
            Events.fire("on_card_discarded", { player_key = "player1", card_name = "X", source = src })
            -- catches: the listener without a source filter (review10c W1)
            assert.are.equal(4, State.players.player1.echo)
        end)
    end

    it("W1c. a real cast: the channel's own discard pays nothing (only its cost is spent)", function()
        card_unit("a1", "player1", { 0, 1, 0 }, RAIDER, 3)
        card_unit("far", "player2", { 20, 1, 20 }, RAIDER)
        activate("a1")
        State.players.player1.hand = { "Healing Light" }
        State.players.player1.echo = 10
        local cost = Spells.get_echo_cost("player1", "Healing Light")
        local res = nil
        Spells.play_spell("player1", "Healing Light", { "a1" }, function(r)
            res = r
        end)
        assert.is_table(res)
        assert.is_true(res.valid)
        assert.are.equal(1, #State.players.player1.discard, "the card reached the discard")
        assert.are.equal(10 - cost, State.players.player1.echo)
    end)
end)

-- =========================================================================
-- W2. A grant channel played outside the caster's own activation
-- =========================================================================

describe("S160 W2 -- a grant played in the enemy's activation is driven at once for the caster's unit", function()
    before_each(fresh)
    after_each(teardown)

    ---Red's `a1` is active; Blue casts with the extra-channel grant Chaotic Impulse sets.
    local function board()
        card_unit("a1", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("b2", "player2", { 8, 1, 8 }, RAIDER)
        card_unit("e1", "player1", { 9.6, 1, 8 }, RAIDER)
        activate("a1")
        State.current_activation._extra_channel_for = "player2"
        State.players.player2.echo = 10
        Combat._die_override = 12
        Combat._die_override_persist = true
    end

    it("W2a. Adrenaline Rush: Blue's unit gets the granted-action prompt on Blue's seat", function()
        board()
        State.players.player2.hand = { "Adrenaline Rush" }
        local res = nil
        Spells.play_spell("player2", "Adrenaline Rush", { "b2" }, function(r)
            res = r
        end)
        -- catches: the grant parked on Red's activation with nothing to drive it (review10c W2)
        assert.are.equal("action_granted_ap_choose", ptype())
        assert.are.equal("player2", powner())
        assert.are.equal("b2", State.pending_decision.context.unit_id)
        assert.is_nil(res, "the spell resolves once the granted action is done")
        State.resolve_decision("end_granted")
        assert.is_table(res)
        assert.is_true(res.valid)
        assert.are.equal("a1", State.current_activation.unit_id, "Red's activation goes on")
    end)

    it("W2b. Valorous Command: Blue's unit gets the granted attack prompt on Blue's seat", function()
        board()
        State.players.player2.hand = { "Valorous Command" }
        local res = nil
        Spells.play_spell("player2", "Valorous Command", { "b2" }, function(r)
            res = r
        end)
        assert.are.equal("action_granted_attack_target", ptype())
        assert.are.equal("player2", powner())
        State.resolve_decision({ target_id = "e1", attack_type = "melee" })
        assert.is_table(res)
        assert.is_true(res.valid)
    end)

    it("W2c. in the caster's own activation the grant is left for the spell tail's drain, as before", function()
        card_unit("a1", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e2", "player2", { 20, 1, 20 }, RAIDER)
        activate("a1")
        State.players.player1.hand = { "Adrenaline Rush" }
        State.players.player1.echo = 10
        local res = nil
        Spells.play_spell("player1", "Adrenaline Rush", { "a1" }, function(r)
            res = r
        end)
        assert.is_table(res)
        assert.is_nil(ptype(), "nothing raised inside the resolver")
        local ga = State.current_activation.granted_actions[#State.current_activation.granted_actions]
        assert.are.equal("ap_action", ga.action)
        assert.is_nil(ga.skipped)
    end)

    it("W2d. Spells.grant_out_of_own_activation reads the active unit's controller", function()
        card_unit("a1", "player1", { 0, 1, 0 }, RAIDER)
        activate("a1")
        assert.is_true(Spells.grant_out_of_own_activation("player2"))
        assert.is_false(Spells.grant_out_of_own_activation("player1"))
    end)
end)

-- =========================================================================
-- R26. Entrap the Mind: an ally, not one "you own"
-- =========================================================================

describe("S160 R26 -- a unit controlled through Entrap the Mind is not one its controller owns", function()
    before_each(fresh)
    after_each(teardown)

    local function controlled()
        card_unit("t", "player1", { 0, 1, 0 }, RAIDER)
        -- the Entrap flip (Legacies.resolve_entrap_the_mind): owner = the controller, true owner kept
        State.units.t.owner = "player2"
        State.units.t._entrapped_true_owner = "player1"
        return State.units.t
    end

    it("R26a. State.owns", function()
        local u = controlled()
        assert.is_false(State.owns(u, "player2"), "the controller does not own it")
        assert.is_false(State.owns("t", "player2"))
        card_unit("o", "player2", { 5, 1, 5 }, RAIDER)
        assert.is_true(State.owns("o", "player2"))
        assert.is_false(State.owns(nil, "player2"))
    end)

    it("R26b. Brutal Charge: the controlled unit's charge gets no +2 POW", function()
        controlled()
        EffectRegistry._register_brutal_charge("player2")
        stub(Phases, "is_charging", function(uid)
            return uid == "t"
        end)
        local base = { unit_id = "t", stat_name = "pow_mod", value = 0, context = {} }
        Events.fire("on_compute_stat", base)
        -- catches: the owner-only gate (delegated ruling 7, replaced by 26)
        assert.are.equal(0, base.value)
        State.units.t._entrapped_true_owner = nil
        local own = { unit_id = "t", stat_name = "pow_mod", value = 0, context = {} }
        Events.fire("on_compute_stat", own)
        assert.are.equal(2, own.value, "a unit it owns still gets it")
    end)

    it("R26c. Andravon's Protection is not offered to the controller for the controlled unit", function()
        controlled()
        State.players.player2.hand = { "Shatter" }
        Legacies.register("player2", "Andravon's Protection")
        local payload = { target_id = "t", amount = 4, continuations = {} }
        Events.fire_pipeline("on_damage_about_to_be_dealt", payload)
        -- catches: the owner-only gate
        assert.are.equal(0, #payload.continuations)
        -- control: a unit the seat owns is offered
        card_unit("o", "player2", { 5, 1, 5 }, RAIDER)
        local own = { target_id = "o", amount = 4, continuations = {} }
        Events.fire_pipeline("on_damage_about_to_be_dealt", own)
        assert.are.equal(1, #own.continuations)
    end)

    it("R26d. Divine Retribution does not answer a full prevention on the controlled unit", function()
        controlled()
        card_unit("x", "player1", { 1.6, 1, 0 }, RAIDER)
        Engagement.update()
        Legacies.register("player2", "Divine Retribution")
        local data = { source = "attack", target_id = "t", source_unit_id = "x", continuations = {} }
        Events.fire("on_damage_prevented", data)
        assert.are.equal(0, #data.continuations)
        -- control: the same prevention on a unit Blue owns queues the answer
        card_unit("o", "player2", { 0, 1, 1.6 }, RAIDER)
        card_unit("x2", "player1", { 0, 1, 3.2 }, RAIDER)
        Engagement.update()
        local own = { source = "attack", target_id = "o", source_unit_id = "x2", continuations = {} }
        Events.fire("on_damage_prevented", own)
        assert.are.equal(1, #own.continuations)
    end)

    it("R26e. Rites of Might counts engaged allies the caster OWNS, not the controlled enemy", function()
        controlled()
        card_unit("x", "player1", { 1.6, 1, 0 }, RAIDER)
        card_unit("o", "player2", { 10, 1, 10 }, RAIDER)
        card_unit("y", "player1", { 11.6, 1, 10 }, RAIDER)
        Engagement.update()
        local armed = nil
        stub(Spells, "arm_activation_effect", function(_, d)
            armed = d
        end)
        Spells._resolvers["rites_of_might"]({}, { "o" }, "player2")
        assert.is_table(armed)
        assert.are.equal(1, armed.engaged_count, "o counts; the controlled t does not")
    end)

    it("R26f. Brutal Charge's Knockback 5: not for the controlled unit's charge", function()
        local u = controlled()
        State._legacy_effects = { player2 = { "Brutal Charge" } }
        stub(Phases, "is_charging", function(uid)
            return uid == "t"
        end)
        assert.are.equal(0, EffectRegistry.effective_knockback("t"))
        u._entrapped_true_owner = nil
        assert.are.equal(5, EffectRegistry.effective_knockback("t"), "a unit it owns gets it")
    end)
end)

-- =========================================================================
-- X6. The deploy swap in the answer list
-- =========================================================================

describe("S160 X6 -- the attachment swap at deployment is an answer the remote rows can list", function()
    before_each(fresh)
    after_each(teardown)

    local function values(list)
        local out = {}
        for _, a in ipairs(list) do
            out[#out + 1] = Game.json(a.value)
        end
        return out
    end

    it(
        "X6a. deploy_equip_select with a swap open lists { swap = true } after 'done'; the bot still answers done",
        function()
            local d = { type = "deploy_equip_select", player_key = "player2", context = { can_swap = true } }
            local vals = values(Bot.decision_answers(d))
            local at_done, at_swap = nil, nil
            for i, v in ipairs(vals) do
                if v == '"done"' then
                    at_done = at_done or i
                elseif v == '{"swap":true}' then
                    at_swap = i
                end
            end
            -- catches: no swap answer (review10d X6: auto-answered "done" eleven times)
            assert.is_number(at_swap, table.concat(vals, " "))
            assert.is_true(at_done < at_swap, "behind the bot's own answer")
            assert.are.equal("done", Bot.choose(d), "the plain bot is unchanged")
            local d0 = { type = "deploy_equip_select", player_key = "player2", context = { can_swap = false } }
            for _, v in ipairs(values(Bot.decision_answers(d0))) do
                assert.are_not.equal('{"swap":true}', v)
            end
        end
    )

    it("X6b. deploy_swap_source / target list one Target answer per listed unit", function()
        for _, ty in ipairs({ "deploy_swap_source", "deploy_swap_target" }) do
            local d = {
                type = ty,
                player_key = "player2",
                context = { valid_targets = { { unit_id = "u1" }, { unit_id = "u2" } } },
            }
            local vals = values(Bot.decision_answers(d))
            local joined = table.concat(vals, " ")
            assert.truthy(joined:find('{"target_id":"u1"}', 1, true), joined)
            assert.truthy(joined:find('{"target_id":"u2"}', 1, true), joined)
            assert.are.equal('{"cancel":true}', vals[1], "the bot's own answer stays first")
        end
    end)
end)

-- =========================================================================
-- X7. The Overwatch holder's facts
-- =========================================================================

describe("S160 X7 -- the Overwatch prompt's context", function()
    before_each(fresh)
    after_each(teardown)

    it("X7a. target, attack type, the +2 and the exhaust", function()
        card_unit("h", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("m", "player2", { 1.6, 1, 0 }, RAIDER)
        Engagement.update()
        local c = Templates.overwatch_context("h", "m")
        assert.are.equal("m", c.mover_id)
        assert.are.equal("m", c.target_id)
        assert.are.equal("h", c.holder_id)
        assert.are.equal("melee", c.attack_type)
        assert.are.equal(2, c.pow_bonus)
        assert.is_true(c.exhausts_holder)
        assert.are.same({}, c.free_hits_first, "a melee shot provokes nothing")
    end)

    it("X7b. no legal attack -> no attack type", function()
        card_unit("h", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("m", "player2", { 30, 1, 30 }, RAIDER)
        Engagement.update()
        assert.is_nil(Templates.overwatch_context("h", "m").attack_type)
    end)
end)

-- =========================================================================
-- T1. The console's mulligan placeholders
-- =========================================================================

describe("S160 T1 -- two piloted seats: one mulligan placeholder per seat, nothing about the count", function()
    before_each(function()
        _tts_mock.snapshot()
    end)
    after_each(function()
        State.bot_players = {}
        State.remote_players = {}
        State.pending_decision = nil
        _tts_mock.restore()
        rawset(_G, "C", nil)
    end)

    local function console(args)
        local saved_arg = rawget(_G, "arg")
        local a = { ".", "spec/__s160_no_such_dir__" }
        for _, x in ipairs(args) do
            a[#a + 1] = x
        end
        rawset(_G, "arg", a)
        rawset(_G, "CONSOLE_LIB", true)
        local ok, C = pcall(dofile, "scripts/play_console/console.lua")
        rawset(_G, "arg", saved_arg)
        rawset(_G, "CONSOLE_LIB", nil)
        assert(ok, tostring(C))
        return C
    end

    local function drive(C, pred, cap)
        for _ = 1, cap or 3000 do
            local it = C.pending
            if not it then
                return nil
            end
            if pred(it) then
                return it
            end
            rawget(_G, "pick")(1)
        end
        return nil
    end

    ---The lines tagged with `pk` (the seat whose answer they report) from index `from` on.
    local function lines_of(C, pk, from)
        local out = {}
        for i = from, #C.log do
            if C.log_seat[i] == pk then
                out[#out + 1] = C.log[i]
            end
        end
        return out
    end

    it("T1a. a seat that redraws twice shows the other seat ONE placeholder until both are done", function()
        local C = console({ "p1=sigrith:normal", "p2=thundersteps:normal", "me=both", "seed=3", "record=0" })
        C.go()
        local it = drive(C, function(x)
            return x.decision ~= nil and x.decision.type == "mulligan"
        end)
        assert.truthy(it, "the console reached the first mulligan")
        local first = it.pk
        local n0 = #C.log + 1
        rawget(_G, "send")("mulligan")
        assert.are.equal(first, C.pending and C.pending.pk, "the same seat is asked again")
        rawget(_G, "send")("mulligan")
        rawget(_G, "send")("keep")
        local other = (first == "player1") and "player2" or "player1"
        assert.are.equal(other, C.pending and C.pending.pk, "now the other seat's mulligan")
        local shown = lines_of(C, first, n0)
        -- catches: one placeholder per held answer (helpers.lua act_two; review10a T1)
        assert.are.equal(1, #shown, table.concat(shown, "\n"))
        assert.truthy(shown[1]:find("shown once you have answered", 1, true), shown[1])
        assert.is_nil(shown[1]:find("[revealed]", 1, true))
        -- the other seat answers: then everything is shown
        rawget(_G, "send")("keep")
        local after = table.concat(lines_of(C, first, n0), "\n")
        local revealed = 0
        for _ in after:gmatch("%[revealed%]") do
            revealed = revealed + 1
        end
        assert.are.equal(3, revealed, after)
    end)
end)

-- =========================================================================
-- THE FIX ROUND (the independent review of S160, docs/progress/phase_4i.md "Fix round"):
--   F1  MAJOR-1: a grant driven inside a mover's Overwatch chain (an out-of-turn Liastrum Stride; Hit and Run's
--       move, the pre-S160 path) must not overwrite the mover's stashed continuation (Phases._yield_keep_outer)
--   F2  MINOR-2: a Rush of Salvation absorber killed by a granted attack is a kill, not the DEFENDER's death, and
--       its "nearby" is measured before the body leaves
--   R30 delegated ruling 30: which attacks are declared (its "does NOT open" half overruled by the owner,
--       2026-12-16: every attack opens it)
--   F4  MINOR-4: the behaviours S160 shipped without an example
--   F5  a reload with a new attack window open
-- =========================================================================

local WATCHER = "Arcane Sentinel" -- Overwatch, RNG 10
local STRIDE = "Liastrum Stride" -- channel 1: "An ally performs a move without provoking retaliation."
local HEAL = "Healing Light"
local REVENANT = "Armored Revenant" -- Cleave, Counterattack
local SKIRMISHER = "Twinblades Skirmisher" -- Hit and Run, Onslaught

local function fresh_fix()
    fresh()
    Templates.reset()
    Terrain.reset()
    Phases._move_continuation = nil
    Phases._move_continuation_owns_handoff = nil
    Phases._action_mode = nil
    Phases._reactive_chargers = {}
    State.initiative = "player1"
    State.active_player = "player1"
    State.players.player1.deck = { HEAL, HEAL, HEAL, HEAL }
    State.players.player2.deck = { HEAL, HEAL, HEAL, HEAL }
end

local function teardown_fix()
    Phases._move_continuation = nil
    Phases._move_continuation_owns_handoff = nil
    Phases._reactive_chargers = {}
    teardown()
end

---Answer every prompt with `answer(pd)` until the active unit's menu (or nothing) is up.
---@return string[] the prompts seen, "type@seat"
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

local function hazard_at(pos)
    Terrain.register_terrain({
        guid = "haz",
        card_name = "Noxious Test",
        position = pos,
        radius = 1.0,
        regions = {},
        skills = { { name = "Hazardous", level = 3 } },
    })
end

-- -------------------------------------------------------------------------
-- F1. MAJOR-1
-- -------------------------------------------------------------------------

describe("S160 fix F1 -- a grant driven inside a mover's Overwatch chain keeps the mover's continuation", function()
    before_each(fresh_fix)
    after_each(teardown_fix)

    ---Red's m moves onto a Hazardous piece next to nothing; Blue's Overwatch holder h (1 hp, engaged with Red's e)
    ---takes the ranged shot, e's free hit kills h. `variant`:
    ---  "stride" -- Blue's Chaotic Impulse reveals Liastrum Stride; Blue plays it on z, whose move draws Red's w
    ---  "heal"   -- the control: the revealed card is not a grant
    ---  "hit_and_run" -- e is a Twinblades Skirmisher; Hit and Run's move (driven at once since S132) draws Blue's w
    ---  "adrenaline" -- the revealed card is Adrenaline Rush; z's granted ACTION is the move (the ap move arm)
    local function run(variant)
        hazard_at({ 0, 0, -2 })
        card_unit("m", "player1", { 0, 1, 0 }, RAIDER, 30)
        card_unit("h", "player2", { 6, 1, -2 }, WATCHER, 1)
        local e_card = (variant == "hit_and_run") and SKIRMISHER or RAIDER
        card_unit("e", "player1", { 7.6, 1, -2 }, e_card, 30)
        if variant == "hit_and_run" then
            card_unit("w", "player2", { 20, 1, -2 }, WATCHER, 30)
        else
            card_unit("z", "player2", { -6, 1, -8 }, RAIDER, 30)
            card_unit("w", "player1", { -2, 1, -14 }, WATCHER, 30)
            Legacies.register("player2", "Chaotic Impulse")
            local top = (variant == "stride" and STRIDE) or (variant == "adrenaline" and "Adrenaline Rush") or HEAL
            State.players.player2.deck = { top, HEAL, HEAL }
        end
        activate("m")
        Combat._die_override = 15
        Combat._die_override_persist = true
        local hp0 = State.units.m.health
        local w_prompts, ap_asked = 0, 0
        Phases._action_move("m", { 0, 1, -2 })
        local seen = drive(function(pd)
            if pd.type == "overwatch" then
                if pd.unit_id == "w" then
                    w_prompts = w_prompts + 1
                end
                return { overwatch = (pd.unit_id == "h") }
            elseif pd.type == "chaotic_impulse" then
                return { play = true }
            elseif pd.type == "action_select_spell_target" then
                return { target_id = "z" }
            elseif pd.type == "action_granted_ap_choose" then
                ap_asked = ap_asked + 1
                if ap_asked == 1 then
                    return { destination = { -2, 1, -8 } }
                end
                return "end_granted"
            elseif pd.type == "action_granted_move" then
                if variant == "hit_and_run" then
                    return { destination = { 11, 1, -2 } }
                end
                return { destination = { -2, 1, -8 } }
            elseif pd.type == "swift_reaction" or pd.type == "proactive_swift_window" then
                return nil
            end
            return {}
        end)
        return hp0, seen, w_prompts
    end

    it("F1a. control: the revealed card is no grant -- the mover takes its Hazardous tick", function()
        local hp0, seen = run("heal")
        assert.is_nil(State.units.h, "the free hit killed the holder")
        assert.are.equal(hp0 - 3, State.units.m.health, table.concat(seen, ", "))
        assert.are.equal("action_choose_action@player1", seen[#seen])
    end)

    it("F1b. Liastrum Stride driven out of turn: z's move draws Red's w, and m STILL takes its tick", function()
        local hp0, seen = run("stride")
        local s = table.concat(seen, ", ")
        -- the grant was driven (z moved) and z's move raised a resumes_flow prompt: the nesting under test
        assert.are.equal(-2, State.units.z.position[1], s)
        assert.truthy(s:find("overwatch@player1", 1, true), s)
        -- catches: the plain Phases._yield_after_move in Actions.execute_granted_move overwriting m's stash
        assert.are.equal(hp0 - 3, State.units.m.health, s)
        assert.are.equal("action_choose_action@player1", seen[#seen], "Red's own flow resumed")
        assert.are.equal("m", State.current_activation.unit_id)
        assert.is_nil(Phases._move_continuation, "nothing left in the slot")
    end)

    it("F1f. Adrenaline Rush driven out of turn, its action a move: m still takes its tick", function()
        local hp0, seen = run("adrenaline")
        local s = table.concat(seen, ", ")
        assert.truthy(s:find("action_granted_ap_choose@player2", 1, true), s)
        assert.are.equal(-2, State.units.z.position[1], s)
        assert.truthy(s:find("overwatch@player1", 1, true), s)
        -- catches: the plain yield in execute_granted_ap_action's move arm
        assert.are.equal(hp0 - 3, State.units.m.health, s)
        assert.are.equal("action_choose_action@player1", seen[#seen])
        assert.is_nil(Phases._move_continuation)
    end)

    it("F1c. Hit and Run's move inside the chain (the pre-S160 path) keeps m's continuation too", function()
        local hp0, seen, w_prompts = run("hit_and_run")
        local s = table.concat(seen, ", ")
        assert.is_nil(State.units.h, s)
        assert.are.equal(11, State.units.e.position[1], "e took its Hit and Run move: " .. s)
        assert.are.equal(1, w_prompts, "e's move drew Blue's w: " .. s)
        -- catches: the same overwrite, reached through Templates.offer_hit_and_run (S132)
        assert.are.equal(hp0 - 3, State.units.m.health, s)
        assert.are.equal("action_choose_action@player1", seen[#seen])
        assert.is_nil(Phases._move_continuation)
    end)

    it("F1d. Phases._yield_keep_outer: an empty slot is the plain yield; a full one is put back first", function()
        State.current_activation = { unit_id = "x" }
        State.pending_decision = { type = "overwatch", resumes_flow = true }
        local order = {}
        local function inner()
            order[#order + 1] = "inner"
        end
        -- empty slot: identical to Phases._yield_after_move(inner) -- no hand-off mark
        assert.is_true(Phases._yield_keep_outer(inner))
        assert.are.equal(inner, Phases._move_continuation)
        assert.is_nil(Phases._move_continuation_owns_handoff)
        -- a full slot: the outer stash comes back when the inner one is popped, the mark with it
        local function outer()
            order[#order + 1] = "outer"
        end
        Phases._move_continuation = outer
        Phases._move_continuation_owns_handoff = true
        assert.is_true(Phases._yield_keep_outer(inner))
        assert.are_not.equal(outer, Phases._move_continuation)
        assert.is_true(Phases._move_continuation_owns_handoff, "a nested stash owns its hand-off")
        Phases._move_continuation()
        assert.are.same({ "inner" }, order)
        assert.are.equal(outer, Phases._move_continuation, "the outer stash is back")
        assert.is_true(Phases._move_continuation_owns_handoff, "with its own mark")
        -- nothing outstanding: no yield, nothing written
        Phases._move_continuation = nil
        Phases._move_continuation_owns_handoff = nil
        State.pending_decision = nil
        assert.is_false(Phases._yield_keep_outer(inner))
        assert.is_nil(Phases._move_continuation)
    end)

    it("F1e. a Rush of Salvation run inside the chain (answering a Counterattack) keeps m's continuation", function()
        -- Red's Revenant m moves onto the hazard next to Blue's holder h; h's melee shot hits; m's Counterattack
        -- retaliates (a retaliation opens the declared window, ruling 30); Blue's Rush sends ab beside h; ab's
        -- run draws Red's w2; the run's stash must put m's back (spells_swift.lua rush_absorb: Phases._yield_nested)
        hazard_at({ 0, 0, -2 })
        card_unit("m", "player1", { 0, 1, 0 }, REVENANT, 30)
        card_unit("h", "player2", { 1.6, 1, -2 }, WATCHER, 30)
        card_unit("ab", "player2", { 6, 1, -2 }, RAIDER, 30)
        card_unit("w2", "player1", { 13.5, 1, -2 }, WATCHER, 30)
        activate("m")
        State.players.player2.hand = { "Rush of Salvation" }
        State.players.player2.echo = 10
        Combat._die_override = 15
        Combat._die_override_persist = true
        local hp0, ab0 = State.units.m.health, State.units.ab.health
        local rushed, w2_prompts = false, 0
        Phases._action_move("m", { 0, 1, -2 })
        local seen = drive(function(pd)
            if pd.type == "overwatch" then
                if pd.unit_id == "w2" then
                    w2_prompts = w2_prompts + 1
                end
                return { overwatch = (pd.unit_id == "h") }
            elseif pd.type == "swift_reaction" then
                local ctx = pd.context or {}
                if ctx.window_type == "attack_declared" and not rushed then
                    rushed = true
                    return { card_name = "Rush of Salvation", targets = { "ab", { 3.2, 1, -2 } } }
                end
                return nil
            elseif pd.type == "retaliation_offer" then
                return { retaliate = true }
            end
            return {}
        end)
        local s = table.concat(seen, ", ")
        assert.is_true(rushed, s)
        assert.are.equal(1, w2_prompts, "ab's run drew w2: " .. s)
        assert.is_true(State.units.ab.health < ab0, "ab absorbed the retaliation: " .. s)
        -- h's shot: POW 4 + Overwatch's +2 on a hit; then the hazard's 3
        -- catches: the Rush run's stash written over m's (a plain yield in rush_absorb)
        assert.are.equal(hp0 - 6 - 3, State.units.m.health, s)
        assert.are.equal("action_choose_action@player1", seen[#seen])
        assert.is_nil(Phases._move_continuation)
    end)
end)

-- -------------------------------------------------------------------------
-- F2. MINOR-2
-- -------------------------------------------------------------------------

describe("S160 fix F2 -- a Rush absorber killed by a granted attack: a kill, not the defender's death", function()
    before_each(fresh_fix)
    after_each(teardown_fix)

    ---Blue's r2 attacks Red's a1 through a grant; Red's Rush sends ab (1 hp) beside a1 at `dest`.
    local function run(door, dest)
        card_unit("a1", "player1", { 0, 1, 0 }, RAIDER, 30)
        card_unit("ab", "player1", { -6, 1, 0 }, RAIDER, 1)
        card_unit("r2", "player2", { 1.6, 1, 0 }, RAIDER, 30)
        card_unit("far", "player2", { 20, 1, 20 }, RAIDER)
        activate("a1")
        State.players.player1.hand = { "Rush of Salvation" }
        State.players.player1.echo = 10
        Combat._die_override = 15
        Combat._die_override_persist = true
        local seen = {}
        Events.on("on_attack_resolved", function(d)
            if d.attacker_id == "r2" then
                seen[#seen + 1] = d
            end
        end, { source_id = "s160fix_f2", priority = 1 })
        local res = nil
        if door == "granted" then
            table.insert(State.current_activation.granted_actions, { unit_id = "r2", action = "attack" })
            Actions.execute_granted_attack("r2", "a1", "melee", function(r)
                res = r
            end)
        else
            table.insert(
                State.current_activation.granted_actions,
                { unit_id = "r2", action = "ap_action", ap_budget = 1 }
            )
            Actions.execute_granted_ap_action("r2", "attack", { target_id = "a1", attack_type = "melee" }, function(r)
                res = r
            end)
        end
        local rushed = false
        drive(function(pd)
            if pd.type == "swift_reaction" and pd.context.window_type == "attack_declared" and not rushed then
                rushed = true
                return { card_name = "Rush of Salvation", targets = { "ab", dest } }
            end
            return nil
        end)
        Events.off("s160fix_f2")
        assert.is_true(rushed)
        assert.is_nil(State.units.ab, "the absorber died")
        assert.are.equal(30, State.units.a1.health, "the defender took nothing")
        assert.is_table(res)
        assert.are.equal(1, #seen)
        return seen[1], res
    end

    for _, door in ipairs({ "granted", "granted_ap" }) do
        it(
            "F2a (" .. door .. "). far absorber: a kill, absorber_defeated, NOT defender_defeated, not nearby",
            function()
                local ev, res = run(door, { -1.6, 1, 0 })
                assert.is_true(ev.defeated, "a kill is a kill")
                -- catches: `_after_defeat(absorber_defeated == true)` feeding defender_defeated (Pull skips a live one)
                assert.are.equal(false, ev.defender_defeated)
                assert.is_true(ev.absorber_defeated)
                -- catches: no `defeated_nearby` sent (Cleave counted a kill 3" away)
                assert.are.equal(false, ev.defeated_nearby)
                assert.are.equal("ab", ev.damage_absorber_id)
                assert.is_true(res.defeated)
            end
        )

        it("F2b (" .. door .. "). an absorber killed beside the attacker is nearby", function()
            local ev = run(door, { 0.8, 1, 1.4 })
            assert.are.equal(false, ev.defender_defeated)
            assert.is_true(ev.defeated_nearby, "measured before the body was removed")
        end)
    end

    it("F2c. a granted attack that kills the DEFENDER: defender_defeated, nearby", function()
        card_unit("a1", "player1", { 0, 1, 0 }, RAIDER, 1)
        card_unit("r2", "player2", { 1.6, 1, 0 }, RAIDER, 30)
        card_unit("far", "player1", { 20, 1, 20 }, RAIDER)
        activate("far")
        Combat._die_override = 15
        Combat._die_override_persist = true
        local ev = nil
        Events.on("on_attack_resolved", function(d)
            ev = d
        end, { source_id = "s160fix_f2c", priority = 1 })
        table.insert(State.current_activation.granted_actions, { unit_id = "r2", action = "attack" })
        Actions.execute_granted_attack("r2", "a1", "melee", function() end)
        drive(function()
            return nil
        end)
        Events.off("s160fix_f2c")
        assert.is_table(ev)
        assert.is_true(ev.defeated)
        assert.is_true(ev.defender_defeated)
        assert.are.equal(false, ev.absorber_defeated)
        assert.is_true(ev.defeated_nearby)
    end)
end)

-- -------------------------------------------------------------------------
-- R30. Delegated ruling 30: which attacks are declared (AMENDED S257: the owner, 2026-12-16 -- every attack)
-- -------------------------------------------------------------------------

describe("S160 fix R30 -- the declared window opens for every attack (AMENDED S257)", function()
    before_each(fresh_fix)
    after_each(teardown_fix)

    local function board()
        card_unit("a1", "player1", { 0, 1, 0 }, RAIDER, 30)
        card_unit("r2", "player2", { 1.6, 1, 0 }, RAIDER, 30)
        card_unit("far", "player2", { 20, 1, 20 }, RAIDER)
        activate("a1")
        Combat._die_override = 15
        Combat._die_override_persist = true
    end

    it("R30a. an engagement free hit: the declared, roll and hit windows", function()
        board()
        local n = window_spy()
        Combat.resolve_retaliation("r2", "a1", function() end, "free_hit")
        -- AMENDED S257 (owner, 2026-12-16): "any attack is an attack" -- the free hit opens the declared window (was 0)
        assert.are.equal(1, n("attack_declared"))
        assert.are.equal(1, n("after_attack_roll", "r2"))
        assert.are.equal(1, n("hit_scored", "r2"))
    end)

    it("R30b. a retaliation (Counterattack / Riposte): the declared window opens", function()
        board()
        local n = window_spy()
        Combat.resolve_retaliation("r2", "a1", function() end, "retaliation")
        -- catches: the kind test dropping the retaliation too
        assert.are.equal(1, n("attack_declared", "r2"))
        assert.are.equal(1, n("hit_scored", "r2"))
    end)

    it("R30c. an Overwatch shot: the declared, roll and hit windows", function()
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
        -- AMENDED S257 (owner, 2026-12-16): "any attack is an attack" -- the shot opens the declared window (was 0)
        assert.are.equal(1, n("attack_declared", "h"))
        assert.are.equal(1, n("after_attack_roll", "h"))
        assert.are.equal(1, n("hit_scored", "h"))
    end)

    it("R30d. Cleave's free attack after a retaliation kill: the declared window opens", function()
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
        -- AMENDED S257 (owner, 2026-12-16): "any attack is an attack" -- Cleave's free attack opens it (was 0)
        assert.are.equal(1, n("attack_declared", "cl"))
        assert.are.equal(1, n("hit_scored", "cl"))
    end)

    it("R30e. Fang of the Damned: the declared, roll and hit windows", function()
        board()
        State.units.a1.attachments = { "Fang of the Damned" }
        local n = window_spy()
        local res = nil
        Actions.use_fang("a1", "r2", "melee", function(r)
            res = r
        end)
        drive(function()
            return nil
        end)
        assert.is_table(res)
        assert.is_true(res.valid)
        -- AMENDED S257 (owner, 2026-12-16): "any attack is an attack" -- Fang's free attack opens it (was 0)
        assert.are.equal(1, n("attack_declared", "a1"))
        assert.are.equal(1, n("after_attack_roll", "a1"))
        assert.are.equal(1, n("hit_scored", "a1"))
    end)

    it("R30f. a granted attack and a granted action's attack: the declared window opens", function()
        board()
        local n = window_spy()
        table.insert(State.current_activation.granted_actions, { unit_id = "r2", action = "attack" })
        Actions.execute_granted_attack("r2", "a1", "melee", function() end)
        drive(function()
            return nil
        end)
        assert.are.equal(1, n("attack_declared", "r2"), "execute_granted_attack")
        table.insert(State.current_activation.granted_actions, { unit_id = "r2", action = "ap_action", ap_budget = 1 })
        Actions.execute_granted_ap_action("r2", "attack", { target_id = "a1", attack_type = "melee" }, function() end)
        drive(function()
            return nil
        end)
        assert.are.equal(2, n("attack_declared", "r2"), "the granted action attack")
    end)

    it(
        "R30g. Rush of Salvation in hand against a free hit: offered (declined here); Disembody still offered",
        function()
            board()
            card_unit("ab", "player1", { -3, 1, 0 }, RAIDER, 30)
            State.players.player1.hand = { "Rush of Salvation" }
            local done = 0
            Combat.resolve_retaliation("r2", "a1", function()
                done = done + 1
            end, "free_hit")
            -- AMENDED S257 (owner, 2026-12-16): "any attack is an attack" -- Rush of Salvation is now offered against a
            -- free hit (was: no prompt); declined here, the free hit lands as before
            assert.are.equal("swift_reaction", ptype())
            assert.are.equal("attack_declared", State.pending_decision.context.window_type)
            State.resolve_decision(nil)
            assert.are.equal(1, done)
            State.players.player1.hand = { "Disembody" }
            Combat.resolve_retaliation("r2", "a1", function()
                done = done + 1
            end, "free_hit")
            assert.are.equal("swift_reaction", ptype())
            assert.are.equal("hit_scored", State.pending_decision.context.window_type)
            State.resolve_decision(nil)
            assert.are.equal(2, done)
        end
    )
end)

-- -------------------------------------------------------------------------
-- F4. MINOR-4: the behaviours S160 shipped without an example
-- -------------------------------------------------------------------------

describe("S160 fix F4 -- the attack windows, one example per shape", function()
    before_each(fresh_fix)
    after_each(teardown_fix)

    local function board()
        card_unit("a1", "player1", { 0, 1, 0 }, RAIDER, 30)
        card_unit("r2", "player2", { 1.6, 1, 0 }, RAIDER, 30)
        card_unit("far", "player2", { 20, 1, 20 }, RAIDER)
        activate("a1")
        State.players.player1.echo = 10
    end

    it("F4a. Brewing Fate after a granted (free) attack's roll: the -3 ACC reaches the roll", function()
        board()
        Combat._die_override = 15
        Combat._die_override_persist = true
        State.players.player1.hand = { "Brewing Fate" }
        table.insert(State.current_activation.granted_actions, { unit_id = "r2", action = "attack" })
        local res = nil
        Actions.execute_granted_attack("r2", "a1", "melee", function(r)
            res = r
        end)
        assert.are.equal("swift_reaction", ptype())
        assert.are.equal("after_attack_roll", State.pending_decision.context.window_type)
        State.resolve_decision({ card_name = "Brewing Fate", targets = { "minus" } })
        assert.is_table(res)
        local plain = Combat.resolve_attack("r2", "a1", "melee", 15, { preview = true })
        -- catches: _resolve_free_attack's roll without the window (or the ACC dropped)
        assert.are.equal(plain.acc - 3, res.acc)
    end)

    it("F4b. Fortune's Favor's extra die replaces a granted attack's roll", function()
        board()
        Combat._die_override = 19
        Combat._die_override_persist = true
        State.players.player1.hand = { "Fortune's Favor" }
        table.insert(State.current_activation.granted_actions, { unit_id = "r2", action = "attack" })
        local res = nil
        Actions.execute_granted_attack("r2", "a1", "melee", function(r)
            res = r
        end)
        assert.are.equal("after_attack_roll", State.pending_decision.context.window_type)
        State.resolve_decision({ card_name = "Fortune's Favor", targets = { 1, "new" } })
        assert.is_table(res)
        -- catches: the substituted die dropped (after_attack_roll_then delivering the original 19)
        assert.are.equal(1, res.die_value)
        assert.are.equal("crit_graze", res.result_type, "a natural 1, not the 19's hit")
        assert.are.equal(30 - res.damage, State.units.a1.health)
    end)

    ---Blue's o1 (RNG 10) shoots Red's t1 through a grant; Red redirects with Shifting Winds to t2, 13" from o1:
    ---out of its range, still attacked (FAQ p23).
    local function winds_board()
        card_unit("a1", "player1", { 0, 1, 0 }, RAIDER, 30)
        card_unit("t1", "player1", { 0, 1, -8 }, RAIDER, 30)
        card_unit("t2", "player1", { 0, 1, -13 }, RAIDER, 30)
        card_unit("o1", "player2", { 0, 1, 1.5 }, WATCHER, 30)
        activate("a1")
        State.players.player1.hand = { "Shifting Winds" }
        State.players.player1.echo = 10
        Combat._die_override = 15
        Combat._die_override_persist = true
        assert.is_false(Combat.validate_ranged_attack("o1", "t2").valid, "fixture: t2 is out of o1's reach")
    end
    local function winds(pd)
        if pd.type == "swift_reaction" and pd.context.window_type == "attack_declared" then
            return { card_name = "Shifting Winds", targets = { "t2" } }
        end
        if pd.type == "retaliation_offer" then
            return { retaliate = false }
        end
        return nil
    end

    it("F4c. Shifting Winds on a granted ranged attack: a redirect out of range is still attacked (FAQ p23)", function()
        winds_board()
        table.insert(State.current_activation.granted_actions, { unit_id = "o1", action = "attack" })
        local res = nil
        Actions.execute_granted_attack("o1", "t1", "ranged", function(r)
            res = r
        end)
        drive(winds)
        assert.is_table(res)
        assert.is_true(res.valid, tostring(res.reason))
        assert.are.equal(30, State.units.t1.health)
        -- catches: the redirected target re-validated in _resolve_free_attack
        assert.is_true(State.units.t2.health < 30)
    end)

    it("F4d. the same on a granted action's ranged attack (Adrenaline Rush's door)", function()
        winds_board()
        table.insert(State.current_activation.granted_actions, { unit_id = "o1", action = "ap_action", ap_budget = 1 })
        local res = nil
        Actions.execute_granted_ap_action("o1", "attack", { target_id = "t1", attack_type = "ranged" }, function(r)
            res = r
        end)
        drive(winds)
        assert.is_table(res)
        assert.are.equal(30, State.units.t1.health)
        assert.is_true(State.units.t2.health < 30)
    end)

    it("F4e. Disembody is not offered on a graze (the card needs a hit), and the graze lands", function()
        board()
        -- a natural 9: 9 + ACC 2 = 11 against DEF 12 -- a graze against a Raider
        Combat._die_override = 9
        Combat._die_override_persist = true
        State.players.player1.hand = { "Disembody" }
        local seen = nil
        Combat.resolve_retaliation("r2", "a1", function(r)
            seen = r
        end, "free_hit")
        assert.is_table(seen)
        assert.are.equal("graze", seen.result_type, "fixture: a graze")
        -- catches: hit_scored_then opening on a graze
        assert.is_nil(ptype())
        assert.are.equal(1, #State.players.player1.hand)
        assert.are.equal(30 - seen.damage, State.units.a1.health)
    end)

    it("F4f. Disembody on an Overwatch hit: the graze keeps the shot's +2 POW (pow_mod)", function()
        card_unit("m", "player1", { 0, 1, 0 }, RAIDER, 30)
        card_unit("h", "player2", { 1.6, 1, -2 }, WATCHER, 30)
        activate("m")
        State.players.player1.hand = { "Disembody" }
        State.players.player1.echo = 10
        Combat._die_override = 19
        Combat._die_override_persist = true
        local hp0 = State.units.m.health
        Phases._action_move("m", { 0, 1, -2 })
        local offered = false
        drive(function(pd)
            if pd.type == "overwatch" then
                return { overwatch = true }
            end
            if pd.type == "swift_reaction" and pd.context.window_type == "hit_scored" then
                offered = true
                return { card_name = "Disembody" }
            end
            return nil
        end)
        assert.is_true(offered)
        local graze = Combat.effective_stat("h", "pow_graze", { attack_type = "melee", attacker_id = "h" })
        -- catches: the graze recompute without pow_mod (the shot's +2 lost)
        assert.are.equal(hp0 - (graze + 2), State.units.m.health)
    end)

    it("F4g. a retaliation answered by Rush of Salvation: the absorber takes the swing", function()
        board()
        card_unit("ab", "player1", { -6, 1, 0 }, RAIDER, 30)
        State.players.player1.hand = { "Rush of Salvation" }
        Combat._die_override = 15
        Combat._die_override_persist = true
        local done = 0
        Combat.resolve_retaliation("r2", "a1", function()
            done = done + 1
        end, "retaliation")
        assert.are.equal("attack_declared", State.pending_decision.context.window_type)
        State.resolve_decision({ card_name = "Rush of Salvation", targets = { "ab", { -1.6, 1, 0 } } })
        drive(function()
            return nil
        end)
        assert.are.equal(1, done)
        assert.are.equal(30, State.units.a1.health)
        -- catches: combat.lua dropping the absorber (Combat.apply_damage on the defender)
        assert.is_true(State.units.ab.health < 30)
    end)

    it("F4h. W2: the driven ap grant is marked skipped; a doubled granted callback resolves the spell once", function()
        card_unit("a1", "player1", { 0, 1, 0 }, RAIDER, 30)
        card_unit("b2", "player2", { 8, 1, 8 }, RAIDER, 30)
        activate("a1")
        State.current_activation._extra_channel_for = "player2"
        State.players.player2.echo = 10
        State.players.player2.hand = { "Adrenaline Rush" }
        local driven, cont = nil, nil
        stub(Phases, "_run_granted_ap_action", function(entry, k)
            driven, cont = entry, k
        end)
        local calls, rings = 0, 0
        -- finish's one visible step of its own: the ring is pointed back at Red's active unit (the spell's
        -- resolver_done is itself `once` one layer down, so the spell callback alone cannot see a doubled finish)
        stub(Bridge, "show_movement_range", function()
            rings = rings + 1
        end)
        Spells.play_spell("player2", "Adrenaline Rush", { "b2" }, function()
            calls = calls + 1
        end)
        assert.is_table(driven)
        -- catches: the entry left unmarked (a later drain of Red's activation would offer it again)
        assert.is_true(driven.skipped)
        assert.are.equal(0, calls)
        local rings0 = rings
        cont()
        cont()
        assert.are.equal(1, calls)
        -- catches: _drive_grant_now's finish not one-shot
        assert.are.equal(rings0 + 1, rings, "the ring is restored once")
    end)
end)

-- -------------------------------------------------------------------------
-- F5. A reload with a new attack window open
-- -------------------------------------------------------------------------

describe("S160 fix F5 -- a save written with an attack window open loads to a playable board", function()
    before_each(fresh_fix)
    after_each(teardown_fix)

    ---spec/s68_reload_recovery_spec.lua's reload(): the record, State through serialize -> init -> deserialize, the
    ---module slots a fresh VM lacks, then main.lua's order.
    local function reload()
        local rec = Flow.capture()
        local blob = State.serialize()
        Actions._saved_activation = nil
        Bridge._pending_spell_drop = nil
        Phases._move_continuation = nil
        Phases._move_continuation_owns_handoff = nil
        Phases._action_mode = nil
        Legacies._last_wail_active = false
        SpellsSwift.clear_open_reaction()
        Combat._roll_waiters = {}
        Flow._record = nil
        State.init()
        State.deserialize(blob)
        Flow.load_record(rec)
        Flow.settle_logical()
        Flow.rehydrate_after_load()
        return rec
    end

    local function board()
        card_unit("a1", "player1", { 0, 1, 0 }, RAIDER, 30)
        card_unit("r2", "player2", { 1.6, 1, 0 }, RAIDER, 30)
        card_unit("far", "player2", { 20, 1, 20 }, RAIDER)
        activate("a1")
        State.players.player1.hand = { "Disembody" }
        State.players.player1.echo = 10
        Combat._die_override = 19
        Combat._die_override_persist = true
    end

    it("F5a. a retaliation's hit_scored window: the swing is lost, the active unit's menu is up", function()
        board()
        local done = 0
        Combat.resolve_retaliation("r2", "a1", function()
            done = done + 1
        end, "retaliation")
        assert.are.equal("hit_scored", State.pending_decision.context.window_type)
        local rec = reload()
        assert.are.equal("B", rec.pending.class)
        assert.are.equal("action_choose_action", ptype(), "no freeze: one prompt")
        assert.are.equal("player1", powner())
        assert.are.equal(0, #State._decision_queue)
        assert.are.equal(0, done, "the interrupted retaliation does not resume")
        assert.are.equal(30, State.units.a1.health, "its damage never landed")
        assert.is_true(State.units.a1.exhausted, "the active unit is still in its activation")
        assert.is_falsy(State.units.r2.exhausted, "the retaliator spent nothing")
        assert.are.same({ "Disembody" }, State.players.player1.hand, "the card was not played")
        assert.are.equal(10, State.players.player1.echo)
        assert.is_nil(SpellsSwift.open_reaction())
    end)

    it("F5b. a granted (free) attack's hit_scored window: the attack is lost, the grant stays spent", function()
        board()
        table.insert(State.current_activation.granted_actions, { unit_id = "r2", action = "attack" })
        Actions.execute_granted_attack("r2", "a1", "melee", function() end)
        assert.are.equal("hit_scored", State.pending_decision.context.window_type)
        local rec = reload()
        assert.are.equal("B", rec.pending.class)
        assert.are.equal("action_choose_action", ptype())
        assert.are.equal("player1", powner())
        assert.are.equal(30, State.units.a1.health)
        local ga = State.current_activation.granted_actions[1]
        assert.is_true(ga.consumed, "the grant was consumed before the window: not offered again")
        assert.is_falsy(State.units.r2.exhausted)
        assert.are.same({ "Disembody" }, State.players.player1.hand)
    end)

    it(
        "F5c. a granted action's attack (Adrenaline Rush's door), hit_scored window: attack lost, budget spent",
        function()
            board()
            local entry = { unit_id = "r2", action = "ap_action", ap_budget = 1 }
            table.insert(State.current_activation.granted_actions, entry)
            Actions.execute_granted_ap_action(
                "r2",
                "attack",
                { target_id = "a1", attack_type = "melee" },
                function() end
            )
            assert.are.equal("hit_scored", State.pending_decision.context.window_type)
            local rec = reload()
            assert.are.equal("B", rec.pending.class)
            assert.are.equal("action_choose_action", ptype(), "budget 0: nothing re-offered, Red's menu")
            assert.are.equal("player1", powner())
            assert.are.equal(30, State.units.a1.health)
            assert.are.equal(0, State.current_activation.granted_actions[1].ap_budget, "the 1 AP stays spent")
        end
    )

    it(
        "F5d. W2: a save on the driven grant's own prompt re-offers it from Red's activation, then Red's menu",
        function()
            card_unit("a1", "player1", { 0, 1, 0 }, RAIDER, 30)
            card_unit("b2", "player2", { 8, 1, 8 }, RAIDER, 30)
            card_unit("e1", "player1", { 9.6, 1, 8 }, RAIDER, 30)
            activate("a1")
            State.current_activation._extra_channel_for = "player2"
            State.players.player2.echo = 10
            State.players.player2.hand = { "Valorous Command" }
            Combat._die_override = 12
            Combat._die_override_persist = true
            Spells.play_spell("player2", "Valorous Command", { "b2" }, function() end)
            assert.are.equal("action_granted_attack_target", ptype())
            local rec = reload()
            assert.are.equal("A", rec.pending.class)
            assert.are.equal("action_granted_attack_target", ptype(), "the open grant drains first")
            assert.are.equal("player2", powner())
            State.resolve_decision({ target_id = "e1", attack_type = "melee" })
            assert.is_true(State.units.e1.health < 30, "Blue's attack landed")
            assert.are.equal("action_choose_action", ptype())
            assert.are.equal("player1", powner(), "then Red's activation goes on")
        end
    )
end)
