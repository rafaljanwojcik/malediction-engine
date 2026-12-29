-- S405: possible rules-engine faults reported by the pilots of the 2026-12-28 night's evaluation games
-- (planeval17 "ranked", planeval16 "deck only"). One describe per item that reproduced as an engine fault by the
-- card text; the items that are not faults (or are rule questions for the owner) carry no spec here.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local said
local real_print
local real_prompt_action

local function reset_all()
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
    Legacies.reset()
    ResolutionStack.reset()
    Flow._record = nil
    Phases._move_continuation = nil
    Phases._action_mode = nil
    State.round = 2
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].hand = {}
        State.players[pk].deck = { "Boneclaw Raider", "Boneclaw Raider", "Boneclaw Raider" }
        State.players[pk].discard = {}
        State.players[pk].banish = {}
        State.players[pk].echo = 20
    end
    Combat._die_override = nil
    Combat._die_override_persist = false
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    real_prompt_action = Phases._prompt_action
    Phases._prompt_action = function() end
    said = {}
    real_print = _G.printToAll
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
end)

after_each(function()
    _G.printToAll = real_print
    Phases._prompt_action = real_prompt_action
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.pending_decision = nil
    State._decision_queue = {}
    State.bot_players = {}
    Flow._record = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function chat()
    return table.concat(said, "\n")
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

local function activate(uid)
    State.activation_order = {
        last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = State.units[uid].owner
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid ~= false, "activation refused: " .. tostring(r and r.reason))
end

-- =========================================================================
-- Item B (planeval17 g3): "Reclaim Spell: Whenever an enemy is defeated during this unit's activation, you may play a
-- basic or elite spell from its owner's discard pile." Adrenaline Rush: "An ally performs an action or uses an ability
-- that costs 1AP." Played through Reclaim Spell inside the attack's defeat, the grant was recorded on the activation
-- but the attack's tail raised the menu without draining it: the ally never acted, the card and 3 echo were spent.
describe("S405 B -- a grant cast inside an attack's defeat (Reclaim Spell) is driven", function()
    it("B1. Reclaim Spell plays Adrenaline Rush on an ally: the ally is offered its 1-AP action", function()
        State.players.player2.discard = { "Adrenaline Rush" }
        card_unit("lib", "player1", { 0, 1, 0 }, "Epitaph Librarian")
        card_unit("t", "player2", { 1.6, 1, 0 }, "Boneclaw Raider", 2)
        card_unit("ally", "player1", { 0, 1, 10 }, "Boneclaw Raider")
        activate("lib")
        local granted = {}
        State._decision_auto_resolver = function(d)
            if d.type == "ability_choice" and d.context and d.context.source == "Reclaim Spell" then
                return "Adrenaline Rush"
            end
            if d.type == "action_select_spell_target" then
                return { target_id = "ally" }
            end
            if d.type == "action_granted_ap_choose" then
                granted[#granted + 1] = d
                return "end_granted"
            end
            if d.type == "concurrent_trigger_order" then
                return d.context.options[1].value
            end
            if d.type == "concurrent_trigger_side" then
                return d.context.initiative_player
            end
            return nil
        end
        local menus = 0
        Phases._prompt_action = function()
            menus = menus + 1
        end
        Combat._die_override = 19
        Combat._die_override_persist = true
        Phases._action_attack("lib", "t", "melee")
        Combat._die_override = nil
        Combat._die_override_persist = false
        assert.is_nil(State.units.t, "the attack defeated the enemy: " .. chat())
        assert.are.equal(1, #State.players.player2.banish, "Adrenaline Rush resolved and was banished: " .. chat())
        assert.are.equal(1, #granted, "the ally was offered its granted action: " .. chat())
        assert.are.equal("ally", granted[1].context.unit_id)
        assert.is_true(menus >= 1, "the menu comes back after the grant")
    end)
end)

-- =========================================================================
-- Item H, second half (planeval17 g18): Shatter: "Deal 2 damage to an enemy and destroy one of its equipped items."
-- The item pick is a declared target (public), and the destroy changes the unit's stats, but no line said which item
-- was destroyed: the pilot found out from the unit's changed STATS.
describe("S405 H -- Shatter names the item it destroys", function()
    it("H1. Shatter on a unit carrying Umberland Lantern: the Lantern is destroyed and a line says so", function()
        card_unit("A", "player1", { 0, 1, 0 }, "Boneclaw Raider")
        card_unit("V", "player2", { 3, 1, 0 }, "Boneclaw Raider")
        assert.is_true(EffectRegistry.equip_attachment("V", "Umberland Lantern"))
        activate("A")
        local done = false
        Spells._resolvers["shatter"](Spells.DEFINITIONS["Shatter"], { "V", "Umberland Lantern" }, "player1", function()
            done = true
        end)
        assert.is_true(done)
        assert.truthy(State.units.V, chat())
        local still = false
        for _, a in ipairs(State.units.V.attachments or {}) do
            if a == "Umberland Lantern" or (type(a) == "table" and a.name == "Umberland Lantern") then
                still = true
            end
        end
        assert.is_false(still, "the Lantern came off")
        assert.truthy(chat():find("Shatter destroys Umberland Lantern", 1, true), chat())
    end)
end)

-- =========================================================================
-- Item P (planeval17 g17): Last Wail: "... you may have it perform an action that costs up to 2 AP." FAQ IHRENIV:
-- "Q: When a Spirit I own is defeated, can it perform an ability that costs AP through its Last Wail action? A: Yes."
-- Umbral Cloak gives Teleport (2 AP: "Place this unit anywhere on the battlefield. Provokes retaliation."). The Last
-- Wail grant did not offer it, and `skill Teleport` was refused.
describe("S405 P -- Teleport through a Last Wail action", function()
    it("P1. a defeated Tragedy of the Wronged carrying Umbral Cloak is offered Teleport and is placed", function()
        assert.is_true(Legacies.register("player1", "Last Wail"))
        card_unit("S", "player1", { 0, 1, 0 }, "Tragedy of the Wronged", 1)
        assert.is_true(EffectRegistry.equip_attachment("S", "Umbral Cloak"))
        card_unit("E", "player2", { 0, 1, -6 }, "Akhenzan Shieldmage") -- RNG 8, not engaged with S
        activate("E")
        Combat._die_override = 15
        Combat._die_override_persist = true
        local offered, positions = nil, 0
        local chose = false
        State._decision_auto_resolver = function(d)
            if d.type == "last_wail" then
                return { last_wail = true }
            elseif d.type == "action_granted_ap_choose" then
                if not chose then
                    chose = true
                    offered = {}
                    for _, s in ipairs(d.context.available_skills or {}) do
                        offered[s.skill_name] = true
                    end
                    return { action = "skill", skill_name = "Teleport" }
                end
                return "end_granted"
            elseif d.type == "action_select_skill_position" then
                positions = positions + 1
                return { destination = { 8, 1, 8 } }
            end
            return nil
        end
        local placed = {}
        local real_teleport = Movement.teleport_unit
        Movement.teleport_unit = function(uid, dest, ...)
            local a, b, c = real_teleport(uid, dest, ...)
            if uid == "S" and State.units.S then
                placed[#placed + 1] = { State.units.S.position[1], State.units.S.position[3] }
            end
            return a, b, c
        end
        Actions.perform_attack("E", "S", "ranged", function() end)
        Combat._die_override = nil
        Combat._die_override_persist = false
        assert.is_table(offered, "the Wail's granted prompt was raised: " .. chat())
        assert.is_true(offered.Teleport, "Teleport is offered inside the Last Wail: " .. chat())
        assert.are.equal(1, positions, "the position picker was raised once: " .. chat())
        Movement.teleport_unit = real_teleport
        assert.are.equal(1, #placed, "the Spirit was placed by Teleport: " .. chat())
        assert.is_true(math.abs(placed[1][1] - 8) < 1 and math.abs(placed[1][2] - 8) < 1, chat())
        assert.is_nil(State.units.S, "the Spirit is then removed")
    end)
end)
