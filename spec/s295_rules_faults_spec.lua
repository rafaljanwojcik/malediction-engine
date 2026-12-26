-- S295: eight engine rules faults found in the 120-game plan run (step 4 rules checks). Every fixture unit is a
-- REAL CARD_DB row; the printed text each test relies on is quoted at its describe.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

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
    if APSkills and APSkills.reset then
        APSkills.reset()
    end
    Legacies._last_wail_active = false
    State.current_phase = "action"
    State.round = 3
    State.initiative = "player1"
    State.active_player = "player1"
    State._legacy_effects = {}
    State.terrain_pieces = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.remote_players = {}
    State.relic_deck = {}
    State.husks = {}
    State.activation_spell_effects = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].hand = {}
        State.players[pk].discard = {}
        State.players[pk].banish = {}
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
    State.pending_decision = nil
    State._decision_queue = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.current_activation = nil
    State.activation_spell_effects = {}
    Legacies._last_wail_active = false
    Combat._die_override = nil
    Combat._die_override_persist = false
    Terrain.reset()
    Events.restore(PRISTINE_EVENTS)
    Game.World._current = nil
    _tts_mock.restore()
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
    assert(r and r.valid ~= false, "activation refused: " .. tostring(r and r.reason))
end

-- =====================================================================
-- 1. Energy Drain 2 (skill_taxonomy): "Whenever this unit scores a hit that deals damage, it recovers 2 health."
--    decisions.md: prevented damage is not damage dealt (Stone's Dominance / Thunderous Devastation rulings).
-- =====================================================================
describe("S295 item 1: Energy Drain needs a hit that DEALS damage", function()
    before_each(fresh)
    after_each(teardown)

    local function board(guard)
        card_unit("F", "player1", { 0, 1, 0 }, "Fleshripper", 11) -- Energy Drain 2, POW 5/2, ACC 3
        card_unit("S", "player2", { 1, 1, 0 }, "Akhenzan Shieldmage") -- Resistance 1, DEF 13, HP 12
        activate("F")
        if guard then
            -- Resonant Guard X = 4 armed on the defender: 5 - 4 prevented, Resistance 1 takes the last point
            Spells.arm_activation_effect("resonant_guard", { target_id = "S", spell_count = 4 })
        end
        State._decision_auto_resolver = function()
            return {}
        end
        Combat._die_override = 15 -- 15 + 3 = 18 vs 13: a hit, not a critical
        Combat._die_override_persist = true
    end

    it("1a. a hit fully prevented (Resonant Guard 4 + Resistance 1 on 5) heals nothing (g077)", function()
        board(true)
        local res = nil
        Actions.perform_attack("F", "S", "melee", function(r)
            res = r
        end)
        assert.are.equal(12, State.units.S.health, "precondition: nothing was dealt")
        assert.are.equal(11, State.units.F.health, "no damage dealt: no Energy Drain heal")
        assert.is_not_nil(res)
    end)

    it("1b. control: the same hit with no prevention deals 4 and heals 2", function()
        board(false)
        Actions.perform_attack("F", "S", "melee", function() end)
        assert.are.equal(8, State.units.S.health, "precondition: 5 - Resistance 1 dealt")
        assert.are.equal(13, State.units.F.health)
    end)

    it("1c. the gate reads the booked damage: dealt_to 0 queues nothing; no tally keeps the rolled figure", function()
        local payload = {
            attacker_id = "F",
            target_id = "S",
            attack_type = "melee",
            result = { result_type = "hit", damage = 5, dealt_to = { S = 0 } },
            continuations = {},
        }
        card_unit("F", "player1", { 0, 1, 0 }, "Fleshripper", 11)
        Events.fire_ordered("on_attack_resolved", payload)
        assert.are.equal(0, #payload.continuations, "a booked 0: no heal queued")
        payload.result.dealt_to = nil
        Events.fire_ordered("on_attack_resolved", payload)
        assert.are.equal(1, #payload.continuations, "nothing booked: the rolled damage decides, as before")
    end)
end)

-- =====================================================================
-- 2. Disembody (card_database): "As a hit is scored against an ally, that hit becomes a graze. If it does, at the
--    end of this activation that ally may perform a move without provoking retaliation."
-- =====================================================================
describe("S295 item 2: Disembody is not offered again once the hit is a graze", function()
    before_each(fresh)
    after_each(teardown)

    local function board()
        card_unit("A", "player1", { 0, 1, 0 }, "Fleshripper") -- ACC 3, POW 5/2
        card_unit("D", "player2", { 1.5, 1, 0 }, "Abyssal Hybrid") -- DEF 8, HP 12
        card_unit("P", "player2", { 20, 1, 0 }, "Abyssal Hybrid")
        State.players.player2.hand = { "Disembody", "Disembody" }
        State.players.player2.echo = 10
        activate("A")
        Combat._die_override = 15 -- 15 + 3 = 18 vs 8: a hit
    end

    it("2a. the second copy is not offered for the same blow; one card, one echo price, one move (g085p2)", function()
        board()
        local result = nil
        Actions.perform_attack("A", "D", "melee", function(r)
            result = r
        end)
        assert.are.equal("swift_reaction", State.pending_decision and State.pending_decision.type)
        State.resolve_decision({ card_name = "Disembody" })
        local d = State.pending_decision
        local offered_again = false
        if d and d.type == "swift_reaction" then
            for _, c in ipairs((d.context or {}).available_swifts or {}) do
                if c == "Disembody" then
                    offered_again = true
                end
            end
            State.resolve_decision("pass")
        end
        assert.is_false(offered_again, "Disembody re-offered on a hit that is already a graze")
        assert.is_table(result)
        assert.is_true(result.converted_to_graze)
        assert.are.equal(8, State.players.player2.echo, "one Disembody paid")
        assert.are.same({ "Disembody" }, State.players.player2.hand)
        assert.are.equal(1, #(State.end_of_activation_grants or {}), "one end-of-activation move")
        assert.are.equal(10, State.units.D.health, "the graze dealt 2")
    end)

    it("2b. the resolver itself does nothing on a blow already converted (no second move)", function()
        board()
        local ctx = { target_id = "D", converted_to_graze = true }
        State.end_of_activation_grants = {}
        assert.is_false(Spells.DEFINITIONS["Disembody"].timing.filter(ctx), "the window filter refuses it")
        SpellsSwift._swift_resolvers["graze_and_move"](Spells.DEFINITIONS["Disembody"], {}, "player2", ctx)
        assert.are.equal(0, #State.end_of_activation_grants, "'If it does': no conversion, no move")
        -- control: an unconverted blow converts and queues the move
        local fresh_ctx = { target_id = "D" }
        assert.is_true(Spells.DEFINITIONS["Disembody"].timing.filter(fresh_ctx))
        SpellsSwift._swift_resolvers["graze_and_move"](Spells.DEFINITIONS["Disembody"], {}, "player2", fresh_ctx)
        assert.is_true(fresh_ctx.converted_to_graze)
        assert.are.equal(1, #State.end_of_activation_grants)
    end)
end)

-- =====================================================================
-- 3. Runefold Acquisition (legacy): "You may play basic or elite spells from your discard pile by spending 1 extra
--    echo ... After resolving its effects, banish that spell." Runefold Ward (swift, cost 4): "As a spell is played,
--    cancel it before resolving its effects." Nothing makes the caster's own counter-counter free.
-- =====================================================================
describe("S295 item 3: a free cast's zero price does not leak into its counter window", function()
    before_each(fresh)
    after_each(teardown)

    local function board(p1_echo)
        Legacies.register("player1", "Runefold Acquisition")
        card_unit("C", "player1", { 0, 1, 0 }, "Fleshripper")
        card_unit("E", "player2", { 6, 1, 0 }, "Abyssal Hybrid")
        activate("C")
        State.players.player1.discard = { "Twin Flames" }
        State.players.player1.hand = { "Runefold Ward" }
        State.players.player1.echo = p1_echo
        State.players.player2.hand = { "Neutralizing Ward" }
        State.players.player2.echo = 10
        stub(Bridge, "move_card_from_discard_to_banish", function()
            return true
        end)
    end

    ---Answers player2's window with Neutralizing Ward and records player1's window (the counter-counter).
    local function drive()
        local p1_windows = {}
        State._decision_auto_resolver = function(d)
            if d.type == "swift_reaction" then
                if d.player_key == "player2" then
                    return { card_name = "Neutralizing Ward" }
                end
                table.insert(p1_windows, d)
                for _, c in ipairs((d.context or {}).available_swifts or {}) do
                    if c == "Runefold Ward" then
                        return { card_name = "Runefold Ward" }
                    end
                end
                return "pass"
            end
            return {}
        end
        Legacies.play_runefold_spell("player1", "Twin Flames", { "E" })
        return p1_windows
    end

    local function offers_ward(windows)
        for _, d in ipairs(windows) do
            for _, c in ipairs((d.context or {}).available_swifts or {}) do
                if c == "Runefold Ward" then
                    return true
                end
            end
        end
        return false
    end

    it("3a. 3 echo left after the Runefold cast: Runefold Ward (4) is not offered (g055p2 / g049p1)", function()
        board(6)
        local windows = drive()
        assert.are.equal(1, #State.players.player2.discard, "precondition: Neutralizing Ward was cast")
        assert.is_false(offers_ward(windows), "Runefold Ward offered with 3 echo: priced at the free cast's 0")
        assert.are.equal(3, State.players.player1.echo)
    end)

    it("3b. 7 echo left: Runefold Ward is offered and charged its printed 4", function()
        board(10)
        local windows = drive()
        assert.is_true(offers_ward(windows), "precondition: the counter-counter window opened")
        assert.are.equal(3, State.players.player1.echo, "10 - 3 (Twin Flames + 1) - 4 (Runefold Ward)")
    end)

    it("3c. the reaction price ignores a caster-scoped free flag; the free cast itself stays free", function()
        board(10)
        local act = State.current_activation
        act._free_next_spell = "player1"
        assert.are.equal(0, Spells.get_echo_cost("player1", "Twin Flames"), "the free cast is free")
        assert.are.equal(4, SpellsSwift.reaction_cost("player1", "Runefold Ward"))
        assert.are.equal("player1", act._free_next_spell, "the flag is handed back")
    end)
end)

-- =====================================================================
-- 4. Rippling Potential (card_database): "Search your deck for up to two different basic or elite channels and
--    reveal them. Add them to your hand. Shuffle your deck. Play one of the revealed spells without spending echo."
-- =====================================================================
describe("S295 item 4: Rippling Potential searches for UP TO two channels", function()
    before_each(fresh)
    after_each(teardown)

    local function board(deck)
        card_unit("C", "player1", { 0, 1, 0 }, "Fleshripper")
        card_unit("E", "player2", { 6, 1, 0 }, "Abyssal Hybrid")
        activate("C")
        State.players.player1.deck = deck
        State.players.player1.hand = { "Rippling Potential" }
        State.players.player1.echo = 20
        stub(Phases, "mirror_deck_takes_to_hand", function() end)
    end

    local function has(list, name)
        for _, c in ipairs(list or {}) do
            if c == name then
                return true
            end
        end
        return false
    end

    local function option_values()
        local out = {}
        for _, o in ipairs((State.pending_decision.context or {}).options or {}) do
            table.insert(out, type(o) == "table" and o.value or o)
        end
        return out
    end

    ---Answers the nested Twin Flames walk: the enemy E, then no second target.
    local function finish_nested()
        local guard = 0
        while State.pending_decision and State.pending_decision.type ~= "action_choose_action" and guard < 6 do
            guard = guard + 1
            local d = State.pending_decision
            if d.type == "action_select_spell_target" then
                local picked = false
                for _, o in ipairs((d.context or {}).options or (d.context or {}).targets or {}) do
                    local v = type(o) == "table" and (o.value or o.target_id or o.unit_id) or o
                    if v == "E" then
                        picked = true
                    end
                end
                if picked or guard == 1 then
                    State.resolve_decision({ target_id = "E" })
                else
                    State.resolve_decision("decline")
                end
            else
                State.resolve_decision("decline")
            end
        end
    end

    it("4a. declining the second pick still searches the first and casts it free (g098p2)", function()
        board({ "Twin Flames", "Dark Bindings", "Healing Light" })
        Phases._action_spell("player1", "Rippling Potential", nil)
        assert.are.equal("action_select_spell_slot_card_name", State.pending_decision.type)
        State.resolve_decision({ card_name = "Twin Flames" })
        assert.are.equal("action_select_spell_slot_card_name", State.pending_decision.type, "slot 2 is asked")
        State.resolve_decision("decline")
        assert.is_not_nil(State.pending_decision, "the cast goes on after the decline")
        if State.pending_decision.type == "action_select_spell_slot_card_name" then
            assert.are.same({ "Twin Flames" }, option_values(), "slot 3 offers only the one revealed channel")
            State.resolve_decision({ card_name = "Twin Flames" })
        end
        finish_nested()
        assert.are.equal(15, State.players.player1.echo, "5 for Rippling Potential, the revealed spell free")
        assert.is_false(has(State.players.player1.deck, "Twin Flames"), "the one channel was searched")
        assert.is_true(has(State.players.player1.deck, "Dark Bindings"), "the declined pick stays in the deck")
        assert.is_true(has(State.players.player1.discard, "Twin Flames"), "and it was cast")
        assert.are.equal(10, State.units.E.health, "Twin Flames dealt 2")
    end)

    it("4b. a deck with ONE eligible channel can still be searched and cast (Unmake is unique)", function()
        board({ "Twin Flames", "Unmake", "Scout's Boots" }) -- Unmake: a unique channel; Scout's Boots: an item
        Phases._action_spell("player1", "Rippling Potential", nil)
        State.resolve_decision({ card_name = "Twin Flames" })
        if State.pending_decision and State.pending_decision.type == "action_select_spell_slot_card_name" then
            State.resolve_decision({ card_name = "Twin Flames" })
        end
        finish_nested()
        assert.are.equal(15, State.players.player1.echo)
        assert.is_true(has(State.players.player1.discard, "Twin Flames"))
    end)

    it("4c. the resolver takes one card (an empty second answer) and still refuses two of the same", function()
        board({ "Twin Flames", "Dark Bindings" })
        State.players.player1.hand = {}
        local r = Spells._resolvers.rippling_potential
        assert.is_function(r, "fixture: the resolver is reachable")
        r(Spells.DEFINITIONS["Rippling Potential"], { "Twin Flames", "", "Twin Flames", "E" }, "player1")
        assert.is_true(has(State.players.player1.discard, "Twin Flames"), "one card searched and cast")
        assert.is_true(has(State.players.player1.deck, "Dark Bindings"))
    end)
end)

-- =====================================================================
-- 5. Reclaim Spell (skill_taxonomy): "Whenever an enemy is defeated during this unit's activation, you may play a basic
--    or elite spell from its owner's discard pile." Trial of Stone (card_database): "An ally performs a melee attack.
--    Then the defender performs a melee attack against that ally." -- with no enemy in melee reach it cannot be played.
-- =====================================================================
describe("S295 item 5: Reclaim Spell lists only spells whose every target slot can be answered", function()
    before_each(fresh)
    after_each(teardown)

    local function board(enemy_pos)
        card_unit("L", "player1", { 0, 1, 0 }, "Fleshripper")
        card_unit("E", "player2", enemy_pos, "Abyssal Hybrid")
        activate("L")
        State.players.player2.discard = { "Trial of Stone" }
        State.players.player1.echo = 10
    end

    local function listed(name)
        for _, n in ipairs(Spells.reclaim_candidates("player1", "player2")) do
            if n == name then
                return true
            end
        end
        return false
    end

    it("5a. Trial of Stone with no enemy in melee reach of any ally is not offered (g105p2)", function()
        board({ 20, 1, 0 })
        assert.is_true(
            Phases._slot_has_candidates(
                "player1",
                Spells.DEFINITIONS["Trial of Stone"],
                Spells.DEFINITIONS["Trial of Stone"].target_slots[1],
                nil
            ),
            "precondition: slot 1 (an ally) has a candidate"
        )
        assert.is_false(listed("Trial of Stone"), "slot 2 (an enemy in melee reach) has none")
        assert.is_false(Spells.spell_target_live("player1", "Trial of Stone"))
    end)

    it("5b. control: an enemy in melee reach -- offered", function()
        board({ 1.5, 1, 0 })
        assert.is_true(listed("Trial of Stone"))
    end)
end)

-- =====================================================================
-- 6. Single Minded (skill_taxonomy): "During this unit's activation, it can only perform either move or attack
--    actions. It may perform a free action of that kind." December 2026 FAQ SINGLE MINDED: no charge, no shift.
--    Necrophage: "Whenever this unit activates, you may banish a unit from any discard pile. This unit gains all the
--    abilities of the banished unit until the end of its activation." (g102p1: Uncaged Experiment, Single Minded 1)
-- =====================================================================
describe("S295 item 6: Single Minded gained mid-activation (Necrophage) is enforced", function()
    before_each(fresh)
    after_each(teardown)

    local function board()
        card_unit("J", "player1", { 0, 1, 0 }, "Mad Jonru, Starving Maw") -- Necrophage, Graft
        card_unit("E", "player2", { 5, 1, 0 }, "Abyssal Hybrid")
        State.players.player2.discard = { "Uncaged Experiment" } -- Nimble 1, Single Minded 1
        stub(Bridge, "move_card_from_discard_to_banish", function()
            return true
        end)
        activate("J")
        assert.are.equal("necrophage", State.pending_decision and State.pending_decision.type)
        State.resolve_decision({ card_name = Necrophage.key("player2", "Uncaged Experiment") })
        assert.are.equal(1, EffectRegistry.has_skill("J", "Single Minded"), "precondition: Single Minded gained")
        assert.is_false(State.current_activation.single_minded, "precondition: gained after the activation-start flag")
    end

    it("6a. a charge, a shift and a skill are refused (g102p1)", function()
        board()
        local _, kind = Phases.action_gate_refusal("J", "charge")
        assert.are.equal("sm_forbidden", kind)
        _, kind = Phases.action_gate_refusal("J", "shift")
        assert.are.equal("sm_forbidden", kind)
        _, kind = Phases.action_gate_refusal("J", "skill")
        assert.are.equal("sm_forbidden", kind)
        assert.is_nil(Phases.action_gate_refusal("J", "move"))
        assert.is_nil(Phases.action_gate_refusal("J", "attack"))
        assert.is_nil(Phases.action_gate_refusal("J", "spell"))
    end)

    it("6b. a paid attack commits to attack-kind: a move is then refused", function()
        board()
        State.units.E.position = { 1.6, 1, 0 }
        Engagement.update()
        Combat._die_override = 2 -- a miss: nothing else happens
        State._decision_auto_resolver = function()
            return {}
        end
        Actions.perform_attack("J", "E", "melee", function() end)
        local _, kind = Phases.action_gate_refusal("J", "move")
        assert.are.equal("sm_locked", kind)
    end)

    it(
        "6c. today's free-action behaviour for a mid-activation gain is unchanged: no Single Minded free action",
        function()
            -- NOT a ruling: whether a gained Single Minded brings its "free action of that kind" is open (owner asked).
            board()
            assert.is_falsy(Actions.has_free_move())
            assert.is_falsy(Actions.sm_free_attack_available("J"))
        end
    )
end)

-- =====================================================================
-- 7. Reaper's Edge (card_database): "Non-Seeker enemies defeated by this unit are banished." Body Harvest: "Banish a
--    unit that has been defeated this activation from your discard pile." Death Undone: "Return an ally that has been
--    defeated this activation from a discard pile to its owner's hand." A banished card is in no discard pile.
-- =====================================================================
describe("S295 item 7: a Reaper's Edge banish is recorded on the defeat log", function()
    before_each(fresh)
    after_each(teardown)

    local function board(edge)
        card_unit("K", "player1", { 0, 1, 0 }, "Knight of the Takras")
        card_unit("V", "player2", { 1.5, 1, 0 }, "Corpseleech")
        if edge then
            assert.is_true(EffectRegistry.equip_attachment("K", "Reaper's Edge", "edge_card", { reason = "play" }))
        end
        activate("K")
        -- g112: a second Corpseleech already in Blue's discard (Feverish Study)
        State.players.player2.discard = { "Corpseleech" }
        State._decision_auto_resolver = function()
            return {}
        end
        local completed = 0
        Combat.apply_damage_seq({ "V" }, 50, { source = "attack", source_unit_id = "K" }, "K", function()
            completed = completed + 1
        end)
        assert.are.equal(1, completed, "precondition: the damage reached its terminal")
        assert.is_nil(State.units.V, "precondition: Corpseleech defeated")
    end

    it("7a. Body Harvest and Death Undone do not count a defeat Reaper's Edge banished (g112p1/p2)", function()
        board(true)
        assert.are.equal(1, #State.players.player2.banish, "precondition: Reaper's Edge banished the defeated card")
        local da = State.current_activation.defeated_allies[1]
        assert.is_true(da.banished, "the defeat log says the card was banished")
        assert.is_false(JonruSpells.harvest_fallen("player2", "Corpseleech"), "Body Harvest: no defeated card here")
        local slot = Spells.DEFINITIONS["Death Undone"].target_slots[1]
        assert.is_false(
            slot.card_filter(CARD_DB["Corpseleech"], "Corpseleech", {}, {}, "player2"),
            "Death Undone: no defeated card in a discard pile"
        )
        SpellsSwift._swift_resolvers["return_defeated"](
            Spells.DEFINITIONS["Death Undone"],
            { "Corpseleech" },
            "player2"
        )
        assert.are.same({}, State.players.player2.hand, "the Feverish Study copy is not returned")
    end)

    it("7b. control: without Reaper's Edge the defeated card is harvestable", function()
        board(false)
        assert.is_falsy(State.current_activation.defeated_allies[1].banished)
        assert.is_true(JonruSpells.harvest_fallen("player2", "Corpseleech"))
    end)
end)

-- =====================================================================
-- 8. Call Spellbound 1 (skill_taxonomy): "Search your deck for a Spellbound unit. You may play it and deploy it within
--    6 inches. Otherwise, reveal it and add it to your hand. Shuffle your deck." In the headless harness (no deck
--    object) the physical mirror failed and the engine's desync repair put the card on the deck bottom (g094p2).
-- =====================================================================
describe("S295 item 8: the headless world keeps a deck-to-hand tutor in the hand", function()
    before_each(fresh)
    after_each(teardown)

    local GARGOYLE = "Spellbound Gargoyle"

    it("8a. Call Spellbound's 'add it to your hand' stays in the hand with no deck object (g094p2)", function()
        Game.World.install({ husks = false })
        stub(Bridge, "_resolve_deck", function()
            return nil
        end)
        stub(Bridge, "shuffle_deck", function() end)
        State.players.player1.deck = { GARGOYLE, "Boneclaw Raider" }
        State.players.player1.echo = 0
        card_unit("N", "player1", { 0, 1, 0 }, "Nariev, Master of the Grotesque")
        activate("N")
        local res = nil
        APSkills.use_skill("N", "Call Spellbound", { GARGOYLE, "hand" }, function(r)
            res = r
        end)
        assert.is_true(res and res.valid, tostring(res and res.reason))
        assert.are.same({ GARGOYLE }, State.players.player1.hand, "the revealed card reached the hand")
        assert.are.same({ "Boneclaw Raider" }, State.players.player1.deck, "and is no longer in the deck")
    end)

    it("8b. the wrapper answers only for a missing deck while a world is current", function()
        Game.World.install({ husks = false })
        stub(Bridge, "_resolve_deck", function()
            return nil
        end)
        local got = nil
        Bridge.take_deck_card_to_hand("player1", GARGOYLE, function(ok)
            got = ok
        end)
        assert.is_true(got, "no deck object in the headless world: nothing physical to mirror")
    end)
end)
