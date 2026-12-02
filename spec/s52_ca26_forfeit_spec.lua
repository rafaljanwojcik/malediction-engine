-- S52 Stage 2 -- CA-26: a free hit / retaliation may be forfeited (§6.6).
-- Audit row CA-26 in docs/architecture/stage2_completeness_audit.md.
--
-- Combat.resolve_retaliation raises a `retaliation_offer` Yes/No at the
-- RETALIATOR's seat before the die. Polarity: `choice.retaliate == false`
-- forfeits; ANYTHING else swings (the auto-resolver default, nil, a string).
-- `Combat._die_override` skips the offer entirely, so every example here runs
-- WITHOUT it and answers the die via State.resolve_decision.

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
    if Templates and Templates.reset then
        Templates.reset()
    end
    if Terrain and Terrain.reset then
        Terrain.reset()
    end
    if Spells and Spells.reset then
        Spells.reset()
    end
    if SpellsSwift and SpellsSwift.reset then
        SpellsSwift.reset()
    end
    if APSkills and APSkills.reset then
        APSkills.reset()
    end
    if Legacies and Legacies.reset then
        Legacies.reset()
    end
    if ResolutionStack and ResolutionStack.reset then
        ResolutionStack.reset()
    end
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    Phases._action_mode = nil
    Phases._move_continuation = nil
    Actions._saved_activation = nil
    Phases.reset_reprompt_bounds()
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
    State.players.player1.color = "Red"
    State.players.player2.color = "Blue"
end

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    Combat._die_override = nil
    Combat._die_override_persist = false
    State._on_pending_decision = nil
    _tts_mock.restore()
end)

-- A feather (1 dmg on a hit) and a hammer (crit 6).
local FEATHER = { acc = 0, pow = "1/0", rng = 0, spd = 4, def = 3, hp = 20 }
local HAMMER = { acc = 0, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 20 }
local SOLDIER = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 20 }

local function unit(id, owner, pos, opts)
    opts = opts or {}
    State.add_test_unit({
        unit_id = id,
        card_name = opts.card_name or id,
        owner = owner,
        position = pos,
        max_health = opts.max_health or 20,
        health = opts.health or 20,
        stats = opts.stats or SOLDIER,
        skills = opts.skills or {},
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

local function open_activation(id)
    local res = Actions.begin_activation(id)
    assert.is_true(res and res.valid or false, "fixture: the activation must open: " .. tostring(res and res.reason))
end

local function capture_prints()
    local lines = {}
    _G.printToAll = function(msg)
        table.insert(lines, tostring(msg))
    end
    return lines
end

local function count_lines(lines, needle)
    local n = 0
    for _, l in ipairs(lines) do
        if string.find(l, needle, 1, true) then
            n = n + 1
        end
    end
    return n
end

---Count on_retaliation_resolved fires.
local function spy_resolved()
    local spy = { n = 0 }
    Events.on("on_retaliation_resolved", function()
        spy.n = spy.n + 1
    end, { source_id = "s52_ca26_spy" })
    return spy
end

---Unit-level fixture: A (p1, Knight-ish) engaged with E (p2).
local function pair(a_opts, e_opts)
    unit("A", "player1", { 0, 1, 0 }, a_opts)
    unit("E", "player2", { 0, 1, 2 }, e_opts or { stats = HAMMER, card_name = "Brute" })
    Engagement.update()
end

---Call resolve_retaliation and record every callback invocation.
local function retaliate(kind)
    local calls = {}
    Combat.resolve_retaliation("E", "A", function(result)
        table.insert(calls, { result = result })
    end, kind or "free_hit")
    return calls
end

local function pending_type()
    return State.pending_decision and State.pending_decision.type
end

describe("S52 CA-26: the retaliation forfeit offer", function()
    before_each(function()
        reset_all()
    end)

    it("1. the offer is raised at the retaliator's seat before any die", function()
        pair({ card_name = "Knight" })
        retaliate("free_hit")

        local d = State.pending_decision
        assert.are.equal("retaliation_offer", d and d.type)
        assert.are.equal("player2", d.player_key, "on E's owner's seat")
        assert.are.equal("E", d.unit_id)
        assert.are.equal("free_hit", d.context.kind)
        assert.are.equal("A", d.context.target_id)
        assert.are.equal("Brute", d.context.retaliator_card)
        assert.are.equal("Knight", d.context.target_card)
    end)

    it("2. forfeit: no die, no damage, no event, callback(nil) once", function()
        pair()
        local resolved = spy_resolved()
        local lines = capture_prints()
        local calls = retaliate("free_hit")
        assert.are.equal("retaliation_offer", pending_type())

        State.resolve_decision({ retaliate = false })

        assert.is_nil(State.pending_decision, "no die_roll raised")
        assert.are.equal(20, State.units.A.health)
        assert.are.equal(0, resolved.n, "on_retaliation_resolved does not fire for a forfeit")
        assert.are.equal(1, #calls, "the callback ran exactly once")
        assert.is_nil(calls[1].result, "with nil -- the no-swing terminal")
        assert.are.equal(1, count_lines(lines, "forfeits the free hit on A"))
    end)

    it("2b. forfeit advances a move's chain to the next engaged enemy's offer", function()
        unit("A", "player1", { 0, 1, 0 })
        unit("E", "player2", { 0, 1, 2 }, { stats = HAMMER })
        unit("E2", "player2", { 0, 1, -2 }, { stats = HAMMER })
        Engagement.update()
        open_activation("A")

        Phases._action_move("A", { 3, 1, 0 })

        local first = State.pending_decision
        assert.are.equal("retaliation_offer", first and first.type)
        State.resolve_decision({ retaliate = false })
        local second = State.pending_decision
        assert.are.equal("retaliation_offer", second and second.type, "the second retaliator is offered next")
        assert.are_not.equal(first.unit_id, second.unit_id)
        State.resolve_decision({ retaliate = false })

        assert.are.equal(20, State.units.A.health, "both forfeited: no damage")
        assert.are.same({ 3, 1, 0 }, State.units.A.position, "the move completed")
    end)

    it("3. retaliate: the die is raised at E's owner and the hit resolves", function()
        pair()
        local resolved = spy_resolved()
        local calls = retaliate("free_hit")

        State.resolve_decision({ retaliate = true })

        local d = State.pending_decision
        assert.are.equal("die_roll", d and d.type)
        assert.are.equal("player2", d.player_key)
        assert.are.equal("free_hit", d.context.reason)
        assert.are.equal(0, #calls, "nothing has resolved yet")

        State.resolve_decision(20)

        assert.is_true(State.units.A.health < 20, "damage applied")
        assert.are.equal(1, resolved.n)
        assert.are.equal(1, #calls)
        assert.are.equal("table", type(calls[1].result))
    end)

    it("4. a nil answer swings (the auto-resolver default)", function()
        pair()
        retaliate("free_hit")
        State.resolve_decision(nil)
        assert.are.equal("die_roll", pending_type())
    end)

    it("4b. a bare string and a field-less table both swing", function()
        pair()
        retaliate("free_hit")
        State.resolve_decision("no")
        assert.are.equal("die_roll", pending_type())

        reset_all()
        pair()
        retaliate("free_hit")
        State.resolve_decision({})
        assert.are.equal("die_roll", pending_type())
    end)

    it("4d. R-S52-9: a bare `false` FORFEITS (a boolean decline is never inverted)", function()
        pair()
        local calls = retaliate("free_hit")
        State.resolve_decision(false)
        assert.is_nil(State.pending_decision, "no die_roll raised")
        assert.are.equal(20, State.units.A.health)
        assert.are.equal(1, #calls)
        assert.is_nil(calls[1].result)
    end)

    it("4e. a bare `true` swings", function()
        pair()
        retaliate("free_hit")
        State.resolve_decision(true)
        assert.are.equal("die_roll", pending_type())
    end)

    it("4c. an auto-resolver that does not know the type gets a swing", function()
        pair()
        local seen = {}
        State._decision_auto_resolver = function(d)
            table.insert(seen, d.type)
            if d.type == "die_roll" then
                return 20
            end
            return nil
        end
        local calls = retaliate("free_hit")
        assert.are.same({ "retaliation_offer", "die_roll" }, seen)
        assert.is_true(State.units.A.health < 20)
        assert.are.equal(1, #calls)
    end)

    it("5. an offer that cannot render swings exactly once", function()
        pair()
        local offer
        State._on_pending_decision = function(d)
            if d.type == "retaliation_offer" then
                offer = d
                error("cannot render")
            end
        end
        local lines = capture_prints()
        local calls = retaliate("free_hit")

        assert.is_not_nil(offer, "PRECONDITION: the offer reached the hook")
        assert.are.equal("die_roll", pending_type(), "refusal -> swing")
        local die = State.pending_decision
        -- A late answer to the refused offer must not run a second terminal.
        offer.callback({ retaliate = false })
        offer.on_refused(offer)
        assert.are.equal(die, State.pending_decision, "still the one die prompt")
        assert.are.equal(0, count_lines(lines, "forfeits"))

        State.resolve_decision(20)
        assert.are.equal(1, #calls, "the chain advances once")
    end)

    it("6. Combat._die_override skips the offer entirely", function()
        pair()
        Combat._die_override = 20
        local calls = retaliate("free_hit")
        assert.is_nil(State.pending_decision, "no offer, no die prompt")
        assert.is_true(State.units.A.health < 20)
        assert.are.equal(1, #calls)
    end)

    it("7. a forfeited free hit still clears the move's undo", function()
        unit("A", "player1", { 0, 1, 0 })
        unit("E", "player2", { 0, 1, 2 }, { stats = HAMMER })
        Engagement.update()
        open_activation("A")

        Phases._action_move("A", { 3, 1, 0 })
        assert.are.equal("retaliation_offer", pending_type())
        assert.is_falsy(State.undo_available, "asking the opponent already ended the undo window")
        State.resolve_decision({ retaliate = false })
        assert.is_falsy(State.undo_available)
        assert.is_nil(State.undo_snapshot)
    end)

    it("8a. Death Throes: forfeiting a lethal hit leaves the mover alive and E unsplashed", function()
        pair({ health = 1, skills = { { name = "Death Throes", level = 4 } } })
        assert.is_truthy(EffectRegistry.has_skill("A", "Death Throes"), "PRECONDITION")
        retaliate("free_hit")
        assert.are.equal("retaliation_offer", pending_type(), "PRECONDITION: E is asked first")
        State.resolve_decision({ retaliate = false })
        assert.is_nil(State.pending_decision, "no die was raised")
        assert.is_not_nil(State.units.A, "A survives")
        assert.are.equal(1, State.units.A.health)
        assert.are.equal(20, State.units.E.health, "no Death Throes splash")
    end)

    it("8b. Death Throes mirror: retaliating kills the mover and E eats the splash", function()
        pair({ health = 1, skills = { { name = "Death Throes", level = 4 } } })
        retaliate("free_hit")
        State.resolve_decision({ retaliate = true })
        State.resolve_decision(20)
        assert.is_nil(State.units.A, "A died")
        assert.are.equal(16, State.units.E.health, "Death Throes 4 splashed E")
    end)

    it("9. a skill-driven Counterattack gets the offer with kind = retaliation", function()
        unit("ATK", "player1", { 0, 1, 0 }, { stats = FEATHER })
        unit("E", "player2", { 0, 1, 2 }, {
            stats = { acc = 0, pow = "3/1", rng = 0, spd = 4, def = 30, hp = 20 },
            skills = { { name = "Counterattack", level = 1 } },
        })
        Engagement.update()
        open_activation("ATK")

        local done = 0
        Actions.perform_attack("ATK", "E", "melee", function()
            done = done + 1
        end)
        assert.are.equal("die_roll", pending_type(), "PRECONDITION: the attacker's own die")
        assert.are.equal("player1", State.pending_decision.player_key)
        State.resolve_decision(20) -- a crit: Counterattack triggers on a hit against

        local d = State.pending_decision
        assert.are.equal("retaliation_offer", d and d.type)
        assert.are.equal("retaliation", d.context.kind)
        assert.are.equal("player2", d.player_key)
        assert.are.equal(0, done, "PRECONDITION: the attack waits on the offer")
        local resolved = spy_resolved()
        State.resolve_decision({ retaliate = false })
        assert.are.equal(20, State.units.ATK.health)
        assert.are.equal(1, done, "a forfeited Counterattack advances perform_attack's chain exactly once")
        assert.are_not.equal("die_roll", pending_type(), "no die after a forfeit")
        assert.are.equal(0, resolved.n, "no on_retaliation_resolved for a forfeit")
    end)
end)

describe("S52 CA-26: the retaliation_offer HUD prompt", function()
    local ui_calls

    before_each(function()
        reset_all()
        ui_calls = {}
        _G.UI.setAttribute = function(id, attr, val)
            table.insert(ui_calls, { id = id, attr = attr, val = val })
        end
    end)

    after_each(function()
        rawset(_G.Player, "Red", nil)
        rawset(_G.Player, "Blue", nil)
    end)

    local function last(id, attr)
        local found
        for _, c in ipairs(ui_calls) do
            if c.id == id and c.attr == attr then
                found = c.val
            end
        end
        return found
    end

    it("10. renders LABEL and both cards (no seat colour) and Retaliate / Forfeit; Btn2 forfeits", function()
        pair({ card_name = "Knight" })
        retaliate("free_hit")
        local d = State.pending_decision
        assert.are.equal("retaliation_offer", d and d.type)

        assert.is_true(UI_Decision.show(d))

        local text = last("enginePromptText", "text") or ""
        assert.is_truthy(text:find("FREE HIT", 1, true), text)
        -- C#7: an OWNED prompt names its seat once, through the badge.
        assert.is_falsy(text:find("Blue", 1, true), "the seat is named by the badge, not the sentence: " .. text)
        assert.is_falsy(text:find("Red", 1, true), text)
        assert.is_truthy(text:find("Brute", 1, true), text)
        assert.is_truthy(text:find("Knight", 1, true), text)
        assert.is_truthy(text:find("Retaliate?", 1, true), text)
        assert.are.equal("Retaliate", last("enginePromptBtn1", "text"))
        assert.are.equal("Forfeit", last("enginePromptBtn2", "text"))

        onDecisionBtn2()
        assert.is_nil(State.pending_decision, "Forfeit resolved with {retaliate=false}: no die")
        assert.are.equal(20, State.units.A.health)
    end)

    it("10b. Btn1 retaliates; the RETALIATION label is used for kind = retaliation", function()
        pair({ card_name = "Knight" })
        retaliate("retaliation")
        assert.is_true(UI_Decision.show(State.pending_decision))
        local text = last("enginePromptText", "text") or ""
        assert.is_truthy(text:find("RETALIATION", 1, true), text)
        assert.is_truthy(text:find("Retaliate?", 1, true), text)
        assert.are.equal("retaliation_offer", pending_type())

        onDecisionBtn1()
        assert.are.equal("die_roll", pending_type())
        assert.are.equal("retaliation", State.pending_decision.context.reason)
    end)

    it("10c. the prompt is OWNED by the retaliator's seat (not owner-less like die_roll)", function()
        pair()
        State.hot_seat = false
        rawset(_G.Player, "Red", { color = "Red", seated = true })
        rawset(_G.Player, "Blue", { color = "Blue", seated = true })
        retaliate("free_hit")
        assert.is_true(UI_Decision.show(State.pending_decision))

        onDecisionBtn2({ color = "Red" })
        assert.are.equal("retaliation_offer", pending_type(), "the mover's seat cannot answer")
        onDecisionBtn2({ color = "Blue" })
        assert.is_nil(State.pending_decision, "the retaliator's seat forfeits")
    end)
end)
