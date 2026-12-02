-- S86 (owner ruling 2026-11-04): Entrap the Mind's grant is a 2 AP BUDGET.
-- The card: "It can use up to 2 AP to perform actions or use its abilities as
-- if it were its own activation" -- two 1-AP actions, or one 2-AP action.
-- Adrenaline Rush ("an action ... that costs 1AP"), Unstoppable Rush ("an
-- action ... that costs up to 2AP") and Last Wail ("perform an action that
-- costs up to 2 AP") stay ONE action (the 2H-53 ruling): their entries carry no
-- `ap_balance`, so Actions.execute_granted_ap_action still consumes them after
-- a single sub-action.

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
require("test_harness")
require("main")

local PRISTINE_EVENTS = Events.snapshot()

local function reset_all()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    for _, m in ipairs({ Templates, Terrain, Spells, SpellsSwift, APSkills, Legacies, ResolutionStack }) do
        if m and m.reset then
            m.reset()
        end
    end
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    Phases._action_mode = nil
    Phases._move_continuation = nil
    Actions._saved_activation = nil
    Phases.reset_reprompt_bounds()
end

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

local function add_unit(id, owner, pos)
    return State.add_test_unit({ unit_id = id, card_name = id, owner = owner, position = pos })
end

local function open_activation(unit_id)
    State.current_phase = "action"
    State.active_player = "player1"
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
    local res = Actions.begin_activation(unit_id)
    assert.is_true(res and res.valid or false, "fixture: the activation must open: " .. tostring(res and res.reason))
end

local function door(unit_id, sub, params)
    local out
    Actions.execute_granted_ap_action(unit_id, sub, params, function(r)
        out = r
    end)
    return out
end

local function entrap_entry(unit_id)
    for _, ga in ipairs(State.current_activation.granted_actions) do
        if ga.unit_id == unit_id then
            return ga
        end
    end
end

describe("S86: Entrap the Mind spends a 2 AP budget across actions", function()
    before_each(function()
        reset_all()
        add_unit("s86_caster", "player1", { 0, 1, 10 })
        add_unit("s86_enemy", "player2", { 0, 1, 0 })
        open_activation("s86_caster")
    end)

    it("production path (no on_done): two 1-AP moves through the door, then the grant is spent", function()
        assert.is_true(Legacies.resolve_entrap_the_mind("player1", "s86_enemy"))
        local entry = entrap_entry("s86_enemy")
        assert.is_true(entry.ap_balance, "Entrap's entry is a budget")

        local r1 = door("s86_enemy", "move", { destination = { 2, 1, 0 } })
        assert.is_true(r1.valid, tostring(r1.reason))
        assert.are.equal(1, entry.ap_budget)
        assert.is_falsy(entry.consumed, "1 AP left: the grant stays open")

        local r2 = door("s86_enemy", "move", { destination = { 4, 1, 0 } })
        assert.is_true(r2.valid, tostring(r2.reason))
        assert.are.equal(0, entry.ap_budget)
        assert.is_true(entry.consumed, "budget spent: the grant is consumed")
        assert.are.equal(4, State.units["s86_enemy"].position[1])

        local r3 = door("s86_enemy", "move", { destination = { 5, 1, 0 } })
        assert.is_false(r3.valid)
        assert.are.equal("no granted AP action available", r3.reason)
    end)

    it("a refused second action is refunded and leaves the remaining 1 AP open", function()
        assert.is_true(Legacies.resolve_entrap_the_mind("player1", "s86_enemy"))
        local entry = entrap_entry("s86_enemy")
        assert.is_true(door("s86_enemy", "move", { destination = { 2, 1, 0 } }).valid)
        local r = door("s86_enemy", "attack", { target_id = "nobody_here" })
        assert.is_false(r.valid)
        assert.are.equal(1, entry.ap_budget, "the refused attack is refunded")
        assert.is_falsy(entry.consumed, "and the grant is still open")
    end)

    it("the flow re-prompts after the first action and returns control once the budget is spent", function()
        local done = 0
        assert.is_true(Legacies.resolve_entrap_the_mind("player1", "s86_enemy", function()
            done = done + 1
        end))
        local entry = entrap_entry("s86_enemy")

        local d1 = State.pending_decision
        assert.are.equal("action_granted_ap_choose", d1 and d1.type)
        assert.are.equal(2, d1.context.ap_budget)
        State.resolve_decision({ destination = { 2, 1, 0 } })

        local d2 = State.pending_decision
        assert.are.equal("action_granted_ap_choose", d2 and d2.type, "a second prompt for the remaining AP")
        assert.are.equal(1, d2.context.ap_budget)
        assert.are.equal(0, done, "control is still with the caster")
        assert.are.equal("player1", State.units["s86_enemy"].owner)
        State.resolve_decision({ destination = { 4, 1, 0 } })

        assert.is_true(entry.consumed)
        assert.are.equal(1, done)
        assert.are.equal("player2", State.units["s86_enemy"].owner, "control returns to the owner")
    end)

    it("End after the first action closes the grant and returns control", function()
        local done = 0
        Legacies.resolve_entrap_the_mind("player1", "s86_enemy", function()
            done = done + 1
        end)
        State.resolve_decision({ destination = { 2, 1, 0 } })
        State.resolve_decision("end_granted")
        assert.are.equal(1, done)
        assert.are.equal("player2", State.units["s86_enemy"].owner)
    end)
end)

describe("S86: the single-action grants are unchanged", function()
    before_each(function()
        reset_all()
        add_unit("s86_caster", "player1", { 0, 1, 10 })
        add_unit("s86_ally", "player1", { 0, 1, 0 })
        open_activation("s86_caster")
    end)

    it("an Unstoppable Rush / Last Wail entry (budget 2, no ap_balance) is consumed by one 1-AP move", function()
        local entry = { unit_id = "s86_ally", action = "ap_action", ap_budget = 2 }
        table.insert(State.current_activation.granted_actions, entry)
        assert.is_true(door("s86_ally", "move", { destination = { 2, 1, 0 } }).valid)
        assert.is_true(entry.consumed)
        local r = door("s86_ally", "move", { destination = { 3, 1, 0 } })
        assert.is_false(r.valid)
        assert.are.equal("no granted AP action available", r.reason)
    end)
end)
