-- S204 (Nar'Tak stage 7): Discharge Spell -- Ka'Raa, Eyes of Avakra.
--
--   "Discharge Spell 2 (1AP): You may discard a spell. If you do, this unit performs an attack that deals 2 extra
--   damage."
--
-- Rulings (docs/decisions.md, Nar'Tak stage 7):
--   * not usable without a spell (channel or swift) in hand, nor without an enemy it could attack (plan ruling 15);
--   * the walk asks the enemy, then the spell (Phases._walk_target_slots, the Fervor shape); backing out spends
--     nothing and the spell stays in hand;
--   * the attack is melee when the target is in melee reach, else ranged (Fervor's FV-b,
--     APSkills.skill_attack_type "any"); the extra damage is the level, on every class (S166 E1 / FB-a);
--   * the discard is a discard (on_card_discarded fires), not a cast: Syphon is not offered, no spell is played.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local KARAA = "Ka'Raa, Eyes of Avakra" -- acc 3, pow 4/2, rng 8, hp 14
local RAIDER = "Boneclaw Raider" -- def 12, hp 12
local HEAL = "Healing Light" -- channel
local DROWN = "Drown in Oblivion" -- swift
local FILLER = "Tarok Beast" -- a unit card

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
    if APSkills and APSkills.reset then
        APSkills.reset()
    end
    if Legacies and Legacies.reset then
        Legacies.reset()
    end
    ResolutionStack.reset()
    Flow._record = nil
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    Combat._die_override = nil
    Combat._die_override_persist = false
end

local saved_print
before_each(function()
    _tts_mock.snapshot()
    reset_all()
    saved_print = _G.printToAll
    _G.printToAll = function() end
end)

after_each(function()
    _G.printToAll = saved_print
    Combat._die_override = nil
    Combat._die_override_persist = false
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.pending_decision = nil
    State._decision_queue = {}
    State.bot_players = {}
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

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

local function die(v)
    Combat._die_override = v
    Combat._die_override_persist = true
end

local function pending_type()
    return State.pending_decision and State.pending_decision.type or nil
end

local function ap()
    return State.current_activation and State.current_activation.ap
end

local function answer_incidental()
    State._on_pending_decision = function(d)
        if d.type == "concurrent_trigger_order" then
            State.resolve_decision({})
        end
    end
end

local function outcomes()
    local list = {}
    Events.on("on_attack_outcome", function(p)
        table.insert(list, { attack_type = p.attack_type, result_type = p.result_type, attacker_id = p.attacker_id })
    end, { source_id = "s204_ds_outcomes" })
    return list
end

local function option_values()
    local out = {}
    for _, o in ipairs((State.pending_decision.context or {}).options or {}) do
        table.insert(out, type(o) == "table" and o.value or o)
    end
    return out
end

local function count(list, name)
    local n = 0
    for _, c in ipairs(list) do
        if c == name then
            n = n + 1
        end
    end
    return n
end

---Red's Ka'Raa at the origin, Blue's Raider `en_x` inches east; Red holds `hand`.
local function board(en_x, hand)
    card_unit("kr", "player1", { 0, 1, 0 }, KARAA)
    card_unit("en", "player2", { en_x or 2, 1, 0 }, RAIDER)
    State.players.player1.echo = 5
    State.players.player1.hand = hand or { HEAL, FILLER }
end

local function begin()
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
    State.active_player = "player1"
    Engagement.update()
    local r = Actions.begin_activation("kr")
    assert(r and r.valid ~= false, "activation refused")
end

---The production seat door: Phases._action_activate, then the skill menu.
local function door(skill_name)
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
    State.active_player = "player1"
    Engagement.update()
    Phases._action_activate("player1", "kr")
    -- S289 (December 2026 FAQ p51): the active seat is offered its proactive swifts (Drown in Oblivion) at the
    -- activation start; passed here.
    local d0 = State.pending_decision
    if d0 and d0.type == "proactive_swift_window" and d0.context and d0.context.step == "activation_start" then
        State.resolve_decision({})
    end
    assert.are.equal("action_choose_action", pending_type())
    local offered = false
    for _, s in ipairs(State.pending_decision.context.available_skills or {}) do
        if s.skill_name == skill_name then
            offered = true
        end
    end
    assert.is_true(offered, skill_name .. " is offered in the skill menu")
    State.resolve_decision({ action = "skill", skill_name = skill_name })
end

local function offered_in_menu(skill_name)
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
    State.active_player = "player1"
    Engagement.update()
    Phases._action_activate("player1", "kr")
    for _, s in ipairs(State.pending_decision.context.available_skills or {}) do
        if s.skill_name == skill_name then
            return true
        end
    end
    return false
end

-- =========================================================================
describe("S204 Discharge Spell: the declaration", function()
    it("DS0. an AP skill at 1 AP, walking slots, an attack of either kind; not a grantable one", function()
        local def = APSkills.DEFINITIONS["Discharge Spell"]
        assert.is_table(def)
        assert.are.equal(1, def.ap_cost)
        assert.are.equal("discharge_spell", def.slots)
        assert.are.equal("any", def.attack_kind)
        assert.is_true(EffectRegistry.is_skill_implemented("Discharge Spell"))
        assert.is_true(Phases._skill_needs_target(def))
        -- a def.slots skill is refused inside a grant (APSkills.grant_refusal), as Fervor is
        assert.is_truthy(APSkills.grant_refusal(def, 2))
    end)
end)

-- =========================================================================
describe("S204 Discharge Spell: when it can be used", function()
    it("DS1. not without a spell in hand (only a unit card held); a channel or a swift is enough", function()
        board(2, { FILLER })
        begin()
        local check = APSkills.can_use_skill("kr", "Discharge Spell")
        assert.is_false(check.valid)
        assert.are.equal("no spell in hand to discard", check.reason)

        State.players.player1.hand = { FILLER, DROWN }
        assert.is_true(APSkills.can_use_skill("kr", "Discharge Spell").valid)
        State.players.player1.hand = { HEAL }
        assert.is_true(APSkills.can_use_skill("kr", "Discharge Spell").valid)
    end)

    it("DS1b. the menu does not offer it without a spell in hand; it does with one", function()
        board(2, { FILLER })
        assert.is_false(offered_in_menu("Discharge Spell"))
        reset_all()
        board(2, { FILLER, HEAL })
        assert.is_true(offered_in_menu("Discharge Spell"))
    end)

    it("DS2. not without an enemy it could attack (beyond RNG 8); offered once one is in range", function()
        board(12, { HEAL })
        begin()
        local check = APSkills.can_use_skill("kr", "Discharge Spell")
        assert.is_false(check.valid)
        assert.are.equal("no valid target", check.reason)
        State.units.en.position = { 9, 1, 0 } -- rim 7.5
        assert.is_true(APSkills.can_use_skill("kr", "Discharge Spell").valid)
    end)
end)

-- =========================================================================
describe("S204 Discharge Spell: the door", function()
    it("DS3. the walk asks the enemy, then a spell from hand (spells only); a hit deals 4 + 2", function()
        board(2, { HEAL, FILLER, DROWN })
        local seen = outcomes()
        answer_incidental()
        die(15) -- 15 + 3 = 18 >= 12
        local discarded = {}
        Events.on("on_card_discarded", function(p)
            table.insert(discarded, p.card_name)
        end, { source_id = "s204_ds_discards" })
        door("Discharge Spell")
        assert.are.equal("action_select_spell_target", pending_type())
        State.resolve_decision({ target_id = "en" })
        assert.are.equal("action_select_spell_slot_card_name", pending_type())
        local opts = option_values()
        table.sort(opts)
        assert.are.same({ DROWN, HEAL }, opts, "spells only, never the unit card")
        State.resolve_decision({ card_name = DROWN })
        assert.are.equal(6, State.units.en.health, "12 - (4 + 2)")
        assert.are.equal(1, ap(), "1 AP spent")
        assert.are.equal(5, State.players.player1.echo, "no echo spent")
        assert.are.equal(0, count(State.players.player1.hand, DROWN))
        assert.are.equal(1, count(State.players.player1.discard, DROWN))
        assert.are.same({ DROWN }, discarded, "a discard: on_card_discarded fires")
        assert.are.equal(1, #seen)
        assert.are.equal("melee", seen[1].attack_type, "in melee reach -> melee")
    end)

    it("DS4. out of melee reach but inside RNG 8: a ranged attack", function()
        board(9, { HEAL })
        local seen = outcomes()
        answer_incidental()
        die(15)
        door("Discharge Spell")
        State.resolve_decision({ target_id = "en" })
        State.resolve_decision({ card_name = HEAL })
        assert.are.equal("ranged", seen[1] and seen[1].attack_type)
        assert.are.equal(6, State.units.en.health)
    end)

    it("DS5. the extra lands on a graze (2 + 2) and a critical graze (1 + 2)", function()
        board(2, { HEAL })
        answer_incidental()
        die(2) -- 2 + 3 = 5 < 12: graze
        door("Discharge Spell")
        State.resolve_decision({ target_id = "en" })
        State.resolve_decision({ card_name = HEAL })
        assert.are.equal(8, State.units.en.health, "12 - (2 + 2)")

        reset_all()
        board(2, { HEAL })
        answer_incidental()
        die(1)
        door("Discharge Spell")
        State.resolve_decision({ target_id = "en" })
        State.resolve_decision({ card_name = HEAL })
        assert.are.equal(9, State.units.en.health, "12 - (1 + 2)")
    end)

    it("DS6. backing out at the spell pick spends nothing and keeps the card", function()
        board(2, { HEAL })
        door("Discharge Spell")
        State.resolve_decision({ target_id = "en" })
        assert.are.equal("action_select_spell_slot_card_name", pending_type())
        State.resolve_decision("cancel")
        assert.are.equal("action_choose_action", pending_type())
        assert.are.equal(2, ap())
        assert.are.same({ HEAL }, State.players.player1.hand)
        assert.are.equal(12, State.units.en.health)
    end)

    it("DS7. the discard is no cast: no Syphon offer, no spell played", function()
        board(2, { HEAL, FILLER })
        answer_incidental()
        die(15)
        local played = 0
        Events.on("on_spell_played", function()
            played = played + 1
        end, { source_id = "s204_ds_played" })
        local raised = {}
        local inner = State._on_pending_decision
        State._on_pending_decision = function(d)
            table.insert(raised, d.type)
            inner(d)
        end
        door("Discharge Spell")
        State.resolve_decision({ target_id = "en" })
        State.resolve_decision({ card_name = HEAL })
        for _, t in ipairs(raised) do
            assert.are_not.equal("optional_discard", t)
        end
        assert.are.equal(0, played)
        assert.are.same({ FILLER }, State.players.player1.hand)
    end)

    it("DS8. a composed answer naming a card that is not a spell, or not held, is refused before anything", function()
        board(2, { HEAL, FILLER })
        begin()
        local res
        APSkills.use_skill("kr", "Discharge Spell", { "en", FILLER }, function(r)
            res = r
        end)
        assert.is_false(res.valid)
        APSkills.use_skill("kr", "Discharge Spell", { "en", DROWN }, function(r)
            res = r
        end)
        assert.is_false(res.valid, "not held")
        assert.are.equal(2, ap(), "the AP is refunded")
        assert.are.same({ HEAL, FILLER }, State.players.player1.hand)
        assert.are.equal(0, #State.players.player1.discard)
        assert.are.equal(12, State.units.en.health)
    end)

    it("DS9. a composed answer with no legal target keeps the spell", function()
        board(20, { HEAL })
        begin()
        local res
        APSkills.use_skill("kr", "Discharge Spell", { "en", HEAL }, function(r)
            res = r
        end)
        assert.is_false(res.valid)
        assert.are.same({ HEAL }, State.players.player1.hand)
    end)
end)
