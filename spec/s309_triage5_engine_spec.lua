-- S309: engine rules faults from the step 5 triage (24 games). Every fixture unit is a REAL CARD_DB row; the
-- printed text each test relies on is quoted at its describe.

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
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.current_activation = nil
    State.activation_spell_effects = {}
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
-- 7. Frenzied (SKILL_DB, lua/cards.lua): "This unit must be activated before allies you own without Frenzied.
--    During its activation, if this unit is not engaged, it must charge an enemy if able."
--    g016p1: after Trample Through left the unit engaged (E3 0.3" away) the engine still refused its end
--    ("Frenzied: must charge an enemy") and offered only a charge on another enemy.
-- =====================================================================
describe("S309 item 7: Frenzied compels a charge only while the unit is not engaged", function()
    before_each(fresh)
    after_each(teardown)

    local function board()
        card_unit("G", "player1", { 0, 1, 0 }, "Paxos Gorehorn") -- Frenzied 1
        card_unit("E8", "player2", { 5, 1, 0 }, "Akhenzan Shieldmage")
        card_unit("E3", "player2", { 0, 1, 14 }, "Akhenzan Shieldmage")
        activate("G")
    end

    it("7a. control: not engaged with an enemy in charge reach, the duty holds and the end is refused", function()
        board()
        assert.is_true(State.current_activation.frenzied_must_charge, "precondition: snapshot at activation start")
        assert.is_true(Actions.frenzied_charge_required("G"))
        local r = Actions.end_activation()
        assert.is_false(r.valid)
    end)

    it("7b. engaged mid-activation (an enemy moved into base contact), the duty is gone and it may end", function()
        board()
        assert.is_true(Actions.frenzied_charge_required("G"), "precondition: compelled before")
        -- an effect brings E3 next to the Frenzied unit during its activation (a pull, a shift, a channel)
        State.units.E3.position = { 0, 1, -1.2 }
        Engagement.update()
        assert.is_true(Engagement.is_engaged("G"), "precondition: now engaged")
        assert.is_true(Movement.can_charge_any("G"), "precondition: a charge is still possible (the old gate's terms)")
        assert.is_false(Actions.frenzied_charge_required("G"))
        local r = Actions.end_activation()
        assert.is_true(r.valid ~= false, tostring(r.reason))
    end)
end)
