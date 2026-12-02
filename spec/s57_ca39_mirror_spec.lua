-- S57 -- CA-39: Arcane Mirroring mirrors the printed text (attack + move + 1-AP
-- ability). Audit row CA-39 in docs/architecture/stage2_completeness_audit.md;
-- owner rulings R-S57-1; contract G25 in docs/architecture/engine_contracts.md.
--
-- Stage A -- the emitters are honest. The `action_resolved` window used to be
-- raised by `Actions.perform_attack` ALONE, with `ap_cost = 1` hard-coded, so a
-- charge (2 AP) and a free attack (0 AP: Single Minded, Cleave) opened a window
-- the card does not grant, and a paid move or a 1-AP skill never opened one.
-- Every example here drives the real door (`Actions.perform_attack`,
-- `Phases._action_move`, `Phases._action_skill`) and reads the context the
-- window was raised with through a spy on `SpellsSwift.check_timing_window`
-- that CALLS THROUGH, so the tails stay real.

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
    Combat._die_override = 20
    Combat._die_override_persist = true
    Phases._action_mode = nil
    Phases._move_continuation = nil
    Actions._saved_activation = nil
    Phases.reset_reprompt_bounds()
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
end

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    Combat._die_override = nil
    Combat._die_override_persist = false
    _tts_mock.restore()
end)

local SOLDIER = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 20 }
local ARCHER = { acc = 0, pow = "2/1", rng = 8, spd = 4, def = 3, hp = 20 }

---@param id string
---@param owner string
---@param pos table
---@param opts table|nil { stats, health, skills, card_name }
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

---Spy on the window raiser: records every `action_resolved` context and calls
---through, so the real scan / tail still runs.
---@return table log  array of { ctx, had_on_done }
local function spy_action_resolved()
    local log = {}
    local orig = SpellsSwift.check_timing_window
    SpellsSwift.check_timing_window = function(window_type, ctx, on_done)
        if window_type == "action_resolved" then
            table.insert(log, { ctx = ctx, had_on_done = on_done ~= nil })
        end
        return orig(window_type, ctx, on_done)
    end
    return log
end

local function pending_type()
    return State.pending_decision and State.pending_decision.type
end

-- =========================================================================
-- A1. The attack emitter reports the AP the attack actually cost
-- =========================================================================

describe("S57 CA-39 Stage A: the attack emitter's ap_cost is the real spend", function()
    before_each(function()
        reset_all()
        unit("A", "player1", { 0, 1, 0 })
        unit("E", "player2", { 0, 1, 1 })
        Engagement.update()
        open_activation("A")
    end)

    it("1a. an ordinary melee attack opens the window with ap_cost 1", function()
        local log = spy_action_resolved()
        Actions.perform_attack("A", "E", "melee", function() end)
        assert.are.equal(1, #log, "one action_resolved per attack")
        assert.are.equal(1, log[1].ctx.ap_cost)
        assert.are.equal("attack", log[1].ctx.action_type)
        assert.are.equal("A", log[1].ctx.actor_id)
    end)

    it("1b. a Single Minded free attack (opts.free) reports ap_cost 0", function()
        State.current_activation.single_minded = true
        local log = spy_action_resolved()
        Actions.perform_attack("A", "E", "melee", function() end, { free = true })
        assert.are.equal(1, #log)
        assert.are.equal(0, log[1].ctx.ap_cost, "a free attack spent nothing; the card says 'by spending 1 AP'")
    end)

    it("1c. a Cleave free attack (opts.free + cleave) reports ap_cost 0", function()
        State.current_activation.free_melee_attack = true
        local log = spy_action_resolved()
        Actions.perform_attack("A", "E", "melee", function() end, { free = true, cleave = true })
        assert.are.equal(1, #log)
        assert.are.equal(0, log[1].ctx.ap_cost)
    end)

    it("1d. the attack half of a charge reports the charge's 2 AP", function()
        -- The charge spends 2 AP up front and grants 1 back so perform_attack's
        -- own spend succeeds (phases.lua _action_charge_execute); is_charging is
        -- still true when the window fires.
        State.current_activation.is_charging = true
        local log = spy_action_resolved()
        Actions.perform_attack("A", "E", "melee", function() end)
        assert.are.equal(1, #log)
        assert.are.equal(Config.AP_COST_CHARGE, log[1].ctx.ap_cost, "a charge is one 2-AP action, not a 1-AP attack")
    end)

    it("1e. the definition's filter therefore withholds Arcane Mirroring after a free attack or a charge", function()
        local def = Spells.DEFINITIONS["Arcane Mirroring"]
        assert.is_falsy(def.timing.filter({ ap_cost = 0 }))
        assert.is_falsy(def.timing.filter({ ap_cost = 2 }))
    end)
end)

-- =========================================================================
-- A2. The move emitter
-- =========================================================================

describe("S57 CA-39 Stage A: a paid 1-AP move opens action_resolved", function()
    before_each(function()
        reset_all()
        unit("M", "player1", { 0, 1, 0 })
        unit("E", "player2", { 20, 1, 20 })
        Engagement.update()
        open_activation("M")
    end)

    it("2a. one window after the move, carrying the mover, the kind and the destination", function()
        local log = spy_action_resolved()
        Phases._action_move("M", { 2, 1, 0 })
        assert.are.equal(1, #log, "exactly one action_resolved per paid move")
        local ctx = log[1].ctx
        assert.are.equal("move", ctx.action_type)
        assert.are.equal("M", ctx.actor_id)
        assert.are.equal(1, ctx.ap_cost)
        assert.is_table(ctx.destination)
        assert.is_true(log[1].had_on_done, "the move tail always has a continuation: async arm only")
        assert.are.equal(1, State.current_activation.ap, "the move itself still cost its 1 AP")
    end)

    it("2b. the window is raised AFTER the move landed and the action menu returns once it closes", function()
        local pos_at_window
        local orig = SpellsSwift.check_timing_window
        SpellsSwift.check_timing_window = function(window_type, ctx, on_done)
            if window_type == "action_resolved" then
                local p = State.units.M.position
                pos_at_window = { p.x or p[1], p.z or p[3] }
            end
            return orig(window_type, ctx, on_done)
        end
        Phases._action_move("M", { 2, 1, 0 })
        assert.is_table(pos_at_window, "the window never opened")
        assert.are.equal(2, pos_at_window[1])
        assert.are.equal("action_choose_action", pending_type(), "the mover's seat gets its menu back")
    end)

    it("2c. a FREE move (Single Minded / Dash grant) opens no window", function()
        State.current_activation.free_move = true
        local log = spy_action_resolved()
        Phases._action_move("M", { 2, 1, 0 })
        assert.are.equal(0, #log, "a free move spends no AP, so the card has no trigger")
        assert.are.equal(2, State.current_activation.ap)
        assert.are.equal("action_choose_action", pending_type())
    end)

    it("2d. a shift (2 AP) opens no window", function()
        local log = spy_action_resolved()
        Phases._action_shift("M", { 1, 1, 0 })
        assert.are.equal(0, #log)
    end)

    it("2e. a granted move (execute_granted_move) opens no window", function()
        unit("G", "player1", { 5, 1, 5 })
        State.current_activation.granted_actions = State.current_activation.granted_actions or {}
        table.insert(State.current_activation.granted_actions, { unit_id = "G", action = "move" })
        local log = spy_action_resolved()
        local res
        Actions.execute_granted_move("G", { 7, 1, 5 }, function(r)
            res = r
        end)
        assert.is_true(res and res.valid or false)
        assert.are.equal(0, #log)
    end)

    it("2f. no window while a swift is already resolving, and the tail is still reached", function()
        ResolutionStack.push({ type = "swift", source_id = "probe" })
        local log = spy_action_resolved()
        Phases._action_move("M", { 2, 1, 0 })
        ResolutionStack.pop()
        assert.are.equal(0, #log)
        assert.are.equal("action_choose_action", pending_type(), "the skipped window must still reach the menu")
    end)

    it("2g. a mover whose activation ended inside on_move_resolved opens no window and hands off once", function()
        local handoffs = 0
        local orig_after = Phases._action_after_activation
        Phases._action_after_activation = function(...)
            handoffs = handoffs + 1
            return orig_after(...)
        end
        Events.on("on_move_resolved", function(data)
            if data.unit_id == "M" then
                -- The shape a lethal Hazardous tick leaves behind.
                State.units.M = nil
                State.current_activation = nil
            end
        end, { source_id = "s57_probe" })
        local log = spy_action_resolved()
        Phases._action_move("M", { 2, 1, 0 })
        assert.are.equal(0, #log, "a dead mover resolved no action the card can mirror")
        assert.are.equal(1, handoffs)
    end)
end)

-- =========================================================================
-- A3. The skill emitter
-- =========================================================================

describe("S57 CA-39 Stage A: a 1-AP skill opens action_resolved", function()
    before_each(function()
        reset_all()
        unit(
            "H",
            "player1",
            { 0, 1, 0 },
            { skills = { { name = "Heal", level = 2 }, { name = "Teleport", level = 1 } } }
        )
        unit("W", "player1", { 3, 1, 0 })
        State.units.W.health = 5
        unit("E", "player2", { 20, 1, 20 })
        Engagement.update()
        open_activation("H")
    end)

    it("3a. Heal (1 AP) opens one window naming the skill and the level used", function()
        local log = spy_action_resolved()
        Phases._action_skill("H", "Heal", { "W" })
        assert.are.equal(1, #log)
        local ctx = log[1].ctx
        assert.are.equal("skill", ctx.action_type)
        assert.are.equal("H", ctx.actor_id)
        assert.are.equal("Heal", ctx.skill_name)
        assert.are.equal(2, ctx.level, "the level the enemy used is what an ally mirrors")
        assert.are.equal(1, ctx.ap_cost)
        assert.are.equal(7, State.units.W.health, "the skill resolved before the window opened")
        assert.are.equal("action_choose_action", pending_type())
    end)

    it("3b. Teleport (2 AP) opens no window", function()
        local log = spy_action_resolved()
        Phases._action_skill("H", "Teleport", { { 6, 1, 6 } })
        assert.are.equal(0, #log)
    end)

    it("3c. a refused skill (no AP) opens no window", function()
        State.current_activation.ap = 0
        local log = spy_action_resolved()
        Phases._action_skill("H", "Heal", { "W" })
        assert.are.equal(0, #log)
        assert.are.equal(5, State.units.W.health)
    end)

    it("3d. a skill used inside a granted sub-activation opens no window", function()
        -- AMENDED S123 (owner ruling 2026-11-15): Heal at RNG 0 reaches nearby
        -- (1"), not 6" -- G moved from x = 6 to 4.5, beside W.
        unit("G", "player1", { 4.5, 1, 0 }, { skills = { { name = "Heal", level = 1 } } })
        State.current_activation.granted_actions = State.current_activation.granted_actions or {}
        local entry = { unit_id = "G", action = "ap_action", ap_budget = 1 }
        table.insert(State.current_activation.granted_actions, entry)
        local log = spy_action_resolved()
        local res
        Actions.execute_granted_ap_action("G", "skill", { skill_name = "Heal", targets = { "W" } }, function(r)
            res = r
        end)
        assert.is_true(res and res.valid or false, tostring(res and res.reason))
        assert.are.equal(6, State.units.W.health)
        assert.are.equal(0, #log, "a granted skill is the GRANT's spend, not the unit's own 1 AP")
    end)

    it("3e. no window while a swift is already resolving", function()
        ResolutionStack.push({ type = "swift", source_id = "probe" })
        local log = spy_action_resolved()
        Phases._action_skill("H", "Heal", { "W" })
        ResolutionStack.pop()
        assert.are.equal(0, #log)
        assert.are.equal("action_choose_action", pending_type())
    end)

    it("3f. an actor killed by the reaction hands the seat off once instead of re-prompting a dead unit", function()
        local handoffs = 0
        local orig_after = Phases._action_after_activation
        Phases._action_after_activation = function(...)
            handoffs = handoffs + 1
            return orig_after(...)
        end
        local orig = SpellsSwift.check_timing_window
        SpellsSwift.check_timing_window = function(window_type, ctx, on_done)
            if window_type == "action_resolved" then
                -- The reaction's mirror killed the actor: the teardown shape
                -- process_defeat leaves behind, then the window closes.
                State.units.H = nil
                State.current_activation = nil
                on_done({ responded = true })
                return nil
            end
            return orig(window_type, ctx, on_done)
        end
        Phases._action_skill("H", "Heal", { "W" })
        assert.are.equal(1, handoffs)
        assert.are_not.equal("action_choose_action", pending_type())
    end)
end)

-- =========================================================================
-- A4. The headline names the kind of action
-- =========================================================================

describe("S57 CA-39 Stage A: the swift-reaction headline for a move / skill trigger", function()
    before_each(function()
        reset_all()
        State.add_test_unit({ unit_id = "atk", owner = "player1", card_name = "Ashen Vanguard" })
        State.add_test_unit({ unit_id = "def", owner = "player2", card_name = "Bone Reaper" })
    end)

    local function headline_for(trigger)
        local captured = nil
        local saved_panel = UI_Decision._show_swift_reaction_panel
        UI_Decision._show_swift_reaction_panel = function() end
        local saved_set = _G.UI.setAttribute
        _G.UI.setAttribute = function(id, attr, value)
            if id == "enginePromptText" and attr == "text" then
                captured = value
            end
            if saved_set then
                return saved_set(id, attr, value)
            end
        end
        local ok, err = pcall(UI_Decision._show_swift_reaction, {
            context = {
                window_type = "action_resolved",
                trigger_context = trigger,
                available_swifts = { "Arcane Mirroring" },
            },
        })
        _G.UI.setAttribute = saved_set
        UI_Decision._show_swift_reaction_panel = saved_panel
        assert(ok, "_show_swift_reaction threw: " .. tostring(err))
        return captured
    end

    it("4a. a move reads as a move, not as an attack on 'a unit'", function()
        local h = headline_for({ actor_id = "atk", action_type = "move", ap_cost = 1 })
        assert.is_not_nil(h:find("Ashen Vanguard", 1, true))
        assert.is_not_nil(h:lower():find("move", 1, true), h)
        assert.is_nil(h:find("attack", 1, true), h)
    end)

    it("4b. a skill names the skill", function()
        local h = headline_for({ actor_id = "atk", action_type = "skill", skill_name = "Heal", level = 2, ap_cost = 1 })
        assert.is_not_nil(h:find("Ashen Vanguard", 1, true))
        assert.is_not_nil(h:find("Heal", 1, true), h)
        assert.is_nil(h:find("attack", 1, true), h)
    end)

    it("4c. the attack headline is unchanged", function()
        local h = headline_for({ actor_id = "atk", target_id = "def", action_type = "attack", attack_type = "melee" })
        assert.is_not_nil(h:find("melee attack", 1, true), h)
        assert.is_not_nil(h:find("Bone Reaper", 1, true))
    end)
end)

-- =========================================================================
-- Stage B -- the mirror: offer liveness per kind, then resolution through the
-- real window and the granted prompts on the CASTER's seat.
-- =========================================================================

local STATUE = { acc = 0, pow = "2/1", rng = 0, spd = "-", def = 3, hp = 20 }

local function count_in(list, name)
    local n = 0
    for _, c in ipairs(list) do
        if c == name then
            n = n + 1
        end
    end
    return n
end

---The responder answers the swift_reaction offer with the card and the ally,
---then retires so the mirror's own prompt lands in State.pending_decision.
local function answer_offer_with(ally_id)
    State._decision_auto_resolver = function(decision)
        if decision.type == "swift_reaction" then
            State._decision_auto_resolver = nil
            return { card_name = "Arcane Mirroring", targets = { ally_id } }
        end
        return nil
    end
end

local function give_mirror(pk)
    table.insert(State.players[pk].hand, "Arcane Mirroring")
    State.players[pk].echo = 10
end

local function assert_swift_done(pk)
    assert.are.equal(0, count_in(State.players[pk].hand, "Arcane Mirroring"), "the card must have left the hand")
    assert.are.equal(1, count_in(State.players[pk].discard, "Arcane Mirroring"), "the card must be in the discard once")
    assert.are.equal(7, State.players[pk].echo, "3 echo, charged once")
    assert.are.equal(0, ResolutionStack.depth(), "the swift's frame must have popped")
end

describe("S57 CA-39 Stage B: the offer is live only when an ally can perform that kind of action", function()
    before_each(function()
        reset_all()
        unit("A", "player1", { 0, 1, 0 })
        open_activation("A")
    end)

    local function live(ctx)
        return SpellsSwift.is_reaction_live("Arcane Mirroring", "action_resolved", ctx, "player2")
    end

    it("1a. a move: live for an ally that can move, not for a stationary one", function()
        unit("X", "player2", { 10, 1, 10 })
        assert.is_true(live({ actor_id = "A", action_type = "move", ap_cost = 1 }))
        State.units.X.stats = STATUE
        assert.is_false(live({ actor_id = "A", action_type = "move", ap_cost = 1 }))
    end)

    it("1b. a melee attack: live only for an ally with a MELEE target -- any enemy, not just the actor", function()
        unit("B", "player1", { 10, 1, 10 })
        unit("X", "player2", { 10, 1, 11 }) -- adjacent to B, far from A
        assert.is_true(live({ actor_id = "A", action_type = "attack", attack_type = "melee", ap_cost = 1 }))
        State.units.X.position = { 10, 1, 15 } -- 4" from B: ranged reach only
        State.units.X.stats = ARCHER
        Engagement.update()
        assert.is_false(live({ actor_id = "A", action_type = "attack", attack_type = "melee", ap_cost = 1 }))
        assert.is_true(live({ actor_id = "A", action_type = "attack", attack_type = "ranged", ap_cost = 1 }))
    end)

    it("1c. a skill: lent to an ally WITHOUT it when it has a legal target; Curse is never mirrored", function()
        unit("X", "player2", { 10, 1, 10 })
        local heal = { actor_id = "A", action_type = "skill", skill_name = "Heal", level = 2, ap_cost = 1 }
        assert.is_true(live(heal), "the card lends the ability (R-S57-1); Heal may target the ally itself")
        local strike = { actor_id = "A", action_type = "skill", skill_name = "Wild Strike", level = 1, ap_cost = 1 }
        assert.is_false(live(strike), "no enemy in melee reach: the ally has no legal Wild Strike target")
        unit("B", "player1", { 10, 1, 11 })
        Engagement.update()
        assert.is_true(live(strike))
        assert.is_false(live({ actor_id = "A", action_type = "skill", skill_name = "Curse", level = 1, ap_cost = 1 }))
    end)

    it("1d. the filter needs a live activation to park the grant in", function()
        local def = Spells.DEFINITIONS["Arcane Mirroring"]
        assert.is_true(def.timing.filter({ ap_cost = 1 }) and true or false)
        State.current_activation = nil
        assert.is_falsy(def.timing.filter({ ap_cost = 1 }))
    end)
end)

describe("S57 CA-39 Stage B: a mirrored ATTACK is the caster's pick among the ally's legal targets", function()
    before_each(function()
        reset_all()
        unit("A", "player1", { 0, 1, 0 })
        unit("B", "player1", { 0, 1, 2 })
        unit("E", "player2", { 0, 1, 1 }) -- A's target
        unit("X", "player2", { 0.5, 1, 1.5 }) -- adjacent to A, B and E: can melee A or B
        Engagement.update()
        open_activation("A")
        give_mirror("player2")
    end)

    it("2a. the target prompt is raised on the caster's seat with only melee targets, and the pick resolves", function()
        answer_offer_with("X")
        local resolved = {}
        Events.on("on_attack_resolved", function(data)
            if data.attacker_id == "X" then
                table.insert(resolved, data)
            end
        end, { source_id = "s57_probe" })

        Phases._action_attack("A", "E", "melee")

        assert.are.equal("action_granted_attack_target", pending_type())
        assert.are.equal("player2", State.pending_decision.player_key)
        local ctx = State.pending_decision.context
        assert.are.equal("X", ctx.unit_id)
        local ids = {}
        for _, t in ipairs(ctx.targets) do
            assert.are.equal("melee", t.attack_type, "only the mirrored attack type is painted")
            ids[t.unit_id] = true
        end
        assert.is_true(ids.A and ids.B or false, "both reachable enemies are offered, not just the actor")
        assert.are.equal(20, State.units.B.health)

        State.resolve_decision({ target_id = "B", attack_type = "melee" })

        assert.is_true(State.units.B.health < 20, "the mirrored attack landed on the caster's pick")
        assert.are.equal(20, State.units.A.health, "the actor was not attacked")
        assert.are.equal(1, #resolved)
        assert.is_true(resolved[1].granted)
        assert_swift_done("player2")
        assert.are.equal("action_choose_action", pending_type(), "the actor's menu returns after the mirror")
    end)

    it("2b. a ranged trigger paints only ranged targets", function()
        State.units.X.stats = ARCHER
        State.units.A.stats = ARCHER
        State.units.X.position = { 4, 1, 1 } -- 4" from everyone: ranged only
        Engagement.update()
        answer_offer_with("X")
        Actions.perform_attack("A", "E", "ranged", function() end)
        assert.are.equal("action_granted_attack_target", pending_type())
        for _, t in ipairs(State.pending_decision.context.targets) do
            assert.are.equal("ranged", t.attack_type)
        end
        State.resolve_decision("decline")
        assert_swift_done("player2")
    end)

    it("2c. declining the pick completes the swift once with nothing attacked", function()
        answer_offer_with("X")
        Phases._action_attack("A", "E", "melee")
        assert.are.equal("action_granted_attack_target", pending_type())
        State.resolve_decision("decline")
        assert.are.equal(20, State.units.A.health)
        assert.are.equal(20, State.units.B.health)
        assert_swift_done("player2")
        assert.are.equal("action_choose_action", pending_type())
    end)

    it("2d. a mirror that kills the active unit hands the seat off instead of re-prompting it", function()
        State.units.A.health = 1
        local handoffs = 0
        local orig_after = Phases._action_after_activation
        Phases._action_after_activation = function(...)
            handoffs = handoffs + 1
            return orig_after(...)
        end
        answer_offer_with("X")
        Phases._action_attack("A", "E", "melee")
        assert.are.equal("action_granted_attack_target", pending_type())
        State.resolve_decision({ target_id = "A", attack_type = "melee" })
        assert.is_nil(State.units.A, "the mirror killed the actor")
        assert.is_nil(State.current_activation)
        assert.are.equal(1, handoffs)
        assert_swift_done("player2")
    end)
end)

describe("S57 CA-39 Stage B: a mirrored MOVE is a granted move on the caster's seat", function()
    before_each(function()
        reset_all()
        unit("M", "player1", { 0, 1, 0 })
        unit("B", "player1", { 10, 1, 10 })
        unit("X", "player2", { 10, 1, 12 }) -- 2" from B: rim-to-rim 0.5, engaged (bases are 0.75")
        Engagement.update()
        open_activation("M")
        give_mirror("player2")
    end)

    it("3a. the move prompt is raised for the ally, the drop moves it, leaving engagement provokes", function()
        answer_offer_with("X")
        local hits = {}
        local orig_ret = Combat.resolve_retaliation
        Combat.resolve_retaliation = function(retaliator, target, cb, label)
            table.insert(hits, { retaliator = retaliator, target = target, label = label })
            return orig_ret(retaliator, target, cb, label)
        end

        Phases._action_move("M", { 2, 1, 0 })

        assert.are.equal("action_granted_move", pending_type())
        assert.are.equal("player2", State.pending_decision.player_key)
        assert.are.equal("X", State.pending_decision.context.unit_id)
        assert.is_false(State.undo_available, "the other seat had a say: the enemy's move is no longer undoable")

        -- S61 (CA-1): was { 10, 1, 15 } -- a base hanging 0.75" over the
        -- edge, which the bounds clause now refuses. 14 still leaves B's
        -- engagement (rim 2.5").
        State.resolve_decision({ destination = { 10, 1, 14 } })

        -- The free hit may be OFFERED to B's seat first (combat.lua
        -- retaliation_offer); answer it when it is.
        if pending_type() == "retaliation_offer" then
            assert.are.equal("player1", State.pending_decision.player_key)
            State.resolve_decision(true)
        end
        assert.are.equal(1, #hits, "X left B's engagement: one free hit")
        assert.are.equal("B", hits[1].retaliator)
        assert.are.equal("free_hit", hits[1].label)

        assert.are.equal(14, State.units.X.position.z or State.units.X.position[3])
        assert.is_true(State.units.X.health < 20, "B's free hit landed before the move")
        assert_swift_done("player2")
        assert.are.equal("action_choose_action", pending_type(), "the mover's menu returns")
        assert.are.equal("player1", State.pending_decision.player_key)
    end)

    it("3b. declining leaves the ally where it was and completes the swift once", function()
        answer_offer_with("X")
        Phases._action_move("M", { 2, 1, 0 })
        assert.are.equal("action_granted_move", pending_type())
        State.resolve_decision("decline")
        assert.are.equal(12, State.units.X.position.z or State.units.X.position[3])
        assert_swift_done("player2")
        assert.are.equal("action_choose_action", pending_type())
    end)

    it("3c. differential: with no mirror in the opponent's hand the move stays undoable", function()
        State.players.player2.hand = {}
        Phases._action_move("M", { 2, 1, 0 })
        assert.are.equal("action_choose_action", pending_type())
        assert.is_true(State.undo_available)
    end)
end)

describe("S57 CA-39 Stage B: a mirrored ABILITY is lent to the ally at the level the enemy used", function()
    before_each(function()
        reset_all()
        unit("H", "player1", { 0, 1, 0 }, { skills = { { name = "Heal", level = 2 } } })
        unit("W", "player1", { 3, 1, 0 })
        State.units.W.health = 5
        unit("X", "player2", { 10, 1, 10 }) -- no Heal of its own
        unit("W2", "player2", { 12, 1, 10 })
        State.units.W2.health = 5
        unit("E", "player2", { 20, 1, 20 })
        Engagement.update()
        open_activation("H")
        give_mirror("player2")
    end)

    it("4a. the skill-target prompt is raised for the ally and the lent Heal resolves at level 2", function()
        assert.is_false(EffectRegistry.has_skill("X", "Heal") and true or false, "fixture: X must not own Heal")
        answer_offer_with("X")
        local used = {}
        Events.on("on_skill_used", function(data)
            if data.unit_id == "X" then
                table.insert(used, data)
            end
        end, { source_id = "s57_probe" })

        Phases._action_skill("H", "Heal", { "W" })

        assert.are.equal(7, State.units.W.health, "the enemy's own Heal resolved first")
        assert.are.equal("action_granted_ap_skill_target", pending_type())
        assert.are.equal("player2", State.pending_decision.player_key)
        assert.are.equal("X", State.pending_decision.context.unit_id)
        assert.are.equal("Heal", State.pending_decision.context.skill_name)

        State.resolve_decision({ target_id = "W2" })

        assert.are.equal(7, State.units.W2.health, "Heal 2 on the ally's pick")
        assert.are.equal(1, #used)
        assert.are.equal(2, used[1].level)
        assert.are.equal("Heal", used[1].skill_name)
        assert_swift_done("player2")
        assert.are.equal("action_choose_action", pending_type())
        assert.are.equal("player1", State.pending_decision.player_key)
        assert.are.equal(1, State.current_activation.ap, "the enemy's AP is untouched by the mirror")
    end)

    it("4b. cancelling the pick completes the swift once with nobody healed", function()
        answer_offer_with("X")
        Phases._action_skill("H", "Heal", { "W" })
        assert.are.equal("action_granted_ap_skill_target", pending_type())
        State.resolve_decision("cancel")
        assert.are.equal(5, State.units.W2.health)
        assert_swift_done("player2")
        assert.are.equal("action_choose_action", pending_type())
    end)

    it("4c. the two has_skill gates accept a lent skill and refuse the same call without it", function()
        State.current_activation.granted_actions = State.current_activation.granted_actions or {}
        local plain = { unit_id = "X", action = "ap_action", ap_budget = 1 }
        table.insert(State.current_activation.granted_actions, plain)
        local res
        Actions.execute_granted_ap_action("X", "skill", { skill_name = "Heal", targets = { "W2" } }, function(r)
            res = r
        end)
        assert.is_false(res.valid)
        assert.is_not_nil(res.reason:find("lacks skill", 1, true), res.reason)
        assert.are.equal(5, State.units.W2.health)

        plain.lent_skill = { name = "Heal", level = 1 }
        Actions.execute_granted_ap_action("X", "skill", { skill_name = "Heal", targets = { "W2" } }, function(r)
            res = r
        end)
        assert.is_true(res.valid, tostring(res.reason))
        assert.are.equal(6, State.units.W2.health, "lent at level 1 heals 1")
    end)

    it("4d. a lent skill covers ONLY the named skill", function()
        State.current_activation.granted_actions = State.current_activation.granted_actions or {}
        local entry = { unit_id = "X", action = "ap_action", ap_budget = 1, lent_skill = { name = "Heal", level = 1 } }
        table.insert(State.current_activation.granted_actions, entry)
        local res
        Actions.execute_granted_ap_action("X", "skill", { skill_name = "Wild Strike", targets = { "E" } }, function(r)
            res = r
        end)
        assert.is_false(res.valid)
        assert.is_not_nil(res.reason:find("lacks skill", 1, true), res.reason)
    end)
end)

describe("S57 CA-39 Stage B: the resolver's contract", function()
    before_each(function()
        reset_all()
        unit("A", "player1", { 0, 1, 0 })
        open_activation("A")
        give_mirror("player2")
    end)

    it("5a. an early return (no such ally) stays SYNCHRONOUS through the dispatcher", function()
        local tail = { n = 0 }
        SpellsSwift.resolve_swift_effect(
            Spells.DEFINITIONS["Arcane Mirroring"],
            "Arcane Mirroring",
            { "nobody" },
            "player2",
            { actor_id = "A", action_type = "move", ap_cost = 1 },
            function()
                tail.n = tail.n + 1
            end
        )
        assert.are.equal(1, tail.n, "the early-return paths must stay SYNCHRONOUS (return nothing)")
        assert.is_nil(State.pending_decision)
    end)

    it("5b. a prompt that cannot be rendered completes the swift exactly once", function()
        unit("X", "player2", { 10, 1, 10 })
        local tail = { n = 0 }
        State._on_pending_decision = function(d)
            if d.type == "action_granted_move" then
                error("simulated HUD render failure")
            end
        end
        local returned = SpellsSwift._swift_resolvers["arcane_mirroring"](
            Spells.DEFINITIONS["Arcane Mirroring"],
            { "X" },
            "player2",
            { actor_id = "A", action_type = "move", ap_cost = 1 },
            function()
                tail.n = tail.n + 1
            end
        )
        assert.is_true(returned, "a resolver that raises a prompt owns resolver_done")
        assert.are.equal(1, tail.n, "a refused prompt must not strand the caller (0) nor double-complete (2)")
        assert.is_nil(State.pending_decision)
        assert.are.equal(10, State.units.X.position.x or State.units.X.position[1])
    end)
end)

-- =========================================================================
-- Review round 1 (S57): the mirror cleans up after itself.
-- =========================================================================

describe("S57 CA-39 review: the mirror's grant entry and overlay are not left behind", function()
    before_each(function()
        reset_all()
    end)

    it("R1. a cancelled lend CLOSES its grant: the ap_action door no longer finds it", function()
        unit("H", "player1", { 0, 1, 0 }, { skills = { { name = "Heal", level = 2 } } })
        unit("W", "player1", { 3, 1, 0 })
        State.units.W.health = 5
        unit("X", "player2", { 10, 1, 10 })
        unit("W2", "player2", { 12, 1, 10 })
        State.units.W2.health = 5
        Engagement.update()
        open_activation("H")
        give_mirror("player2")
        answer_offer_with("X")
        Phases._action_skill("H", "Heal", { "W" })
        assert.are.equal("action_granted_ap_skill_target", pending_type())
        State.resolve_decision("cancel")
        assert_swift_done("player2")

        local mirror_entry
        for _, ga in ipairs(State.current_activation.granted_actions) do
            if ga.mirror == "arcane_mirroring" then
                mirror_entry = ga
            end
        end
        assert.is_table(mirror_entry)
        assert.is_true(mirror_entry.closed, "a lend the caster cancelled must be closed, not merely skipped")

        local res
        Actions.execute_granted_ap_action("X", "skill", { skill_name = "Heal", targets = { "W2" } }, function(r)
            res = r
        end)
        assert.is_false(res.valid, "the stale lend must not be spendable through the door")
        assert.are.equal(5, State.units.W2.health)
    end)

    it("R2. a second mirror of a DIFFERENT skill on the same ally is not poisoned by a cancelled first", function()
        unit("H", "player1", { 0, 1, 0 }, {
            skills = { { name = "Heal", level = 2 }, { name = "Wild Strike", level = 1 } },
        })
        unit("W", "player1", { 3, 1, 0 })
        State.units.W.health = 5
        unit("B", "player1", { 10, 1, 12 }) -- X's Wild Strike target
        unit("E", "player2", { 0, 1, 2 }) -- H's Wild Strike target
        unit("X", "player2", { 10, 1, 10 })
        Engagement.update()
        open_activation("H")
        give_mirror("player2")
        table.insert(State.players.player2.hand, "Arcane Mirroring")

        -- First: Heal, mirrored, then cancelled.
        answer_offer_with("X")
        Phases._action_skill("H", "Heal", { "W" })
        assert.are.equal("action_granted_ap_skill_target", pending_type())
        State.resolve_decision("cancel")
        assert.are.equal(7, State.players.player2.echo)

        -- Second: Wild Strike, mirrored by the same ally.
        answer_offer_with("X")
        Phases._action_skill("H", "Wild Strike", { "E" })
        assert.are.equal("action_granted_ap_skill_target", pending_type())
        assert.are.equal("Wild Strike", State.pending_decision.context.skill_name)
        State.resolve_decision({ target_id = "B" })

        assert.is_true(State.units.B.health < 20, "the second lend must resolve, not hit the stale Heal entry")
        assert.are.equal(4, State.players.player2.echo)
        assert.are.equal(0, State.current_activation.ap)
    end)

    it("R3. after a mirrored move the movement overlay is back on the ACTIVE unit", function()
        unit("M", "player1", { 0, 1, 0 })
        unit("X", "player2", { 10, 1, 10 })
        Engagement.update()
        open_activation("M")
        give_mirror("player2")
        answer_offer_with("X")
        Phases._action_move("M", { 2, 1, 0 })
        assert.are.equal("action_granted_move", pending_type())
        assert.are.equal(
            "X",
            Bridge._movement_range and Bridge._movement_range.unit_id,
            "the ring is on the ally while it drags"
        )
        State.resolve_decision({ destination = { 10, 1, 13 } })
        assert_swift_done("player2")
        assert.are.equal("action_choose_action", pending_type())
        assert.are.equal(
            "M",
            Bridge._movement_range and Bridge._movement_range.unit_id,
            "the ring must return to the mover"
        )
    end)

    it("R4. a skill-target prompt that cannot render still completes the swift when the button clear throws", function()
        unit("H", "player1", { 0, 1, 0 }, { skills = { { name = "Heal", level = 2 } } })
        unit("W", "player1", { 3, 1, 0 })
        State.units.W.health = 5
        unit("X", "player2", { 10, 1, 10 })
        Engagement.update()
        open_activation("H")
        give_mirror("player2")
        answer_offer_with("X")
        -- Verifier (S57): the throw is ARMED only once the render has failed,
        -- so it is spent on the refusal's own clear and not on the pcall'd
        -- paint that precedes the raise (which swallowed it and left this
        -- example green against a bare clear).
        local armed = false
        State._on_pending_decision = function(d)
            if d.type == "action_granted_ap_skill_target" then
                armed = true
                error("simulated HUD render failure")
            end
        end
        -- Throws ONCE -- on the refused prompt's own clear -- then behaves, so
        -- the menu that follows is not sabotaged by the same stub.
        local thrown = false
        local orig_clear = Bridge.clear_unit_buttons
        Bridge.clear_unit_buttons = function(...)
            if armed and not thrown then
                thrown = true
                error("stale userdata")
            end
            return orig_clear(...)
        end
        Phases._action_skill("H", "Heal", { "W" })
        assert.is_true(thrown, "the refused prompt must have reached its button clear")
        State._on_pending_decision = nil
        assert_swift_done("player2")
        assert.are.equal("action_choose_action", pending_type())
    end)
end)

describe("S57 CA-39 review: the mirror's prompts name the card", function()
    before_each(function()
        reset_all()
        unit("A", "player1", { 0, 1, 0 })
        unit("E", "player2", { 0, 1, 1 })
        unit("X", "player2", { 0.5, 1, 1.5 })
        Engagement.update()
        open_activation("A")
        give_mirror("player2")
    end)

    local function hud_text_of(d)
        local captured = nil
        local saved_set = _G.UI.setAttribute
        _G.UI.setAttribute = function(id, attr, value)
            if id == "enginePromptText" and attr == "text" then
                captured = value
            end
            if saved_set then
                return saved_set(id, attr, value)
            end
        end
        local ok, err = pcall(UI_Decision.show, d)
        _G.UI.setAttribute = saved_set
        assert(ok, "UI_Decision.show threw: " .. tostring(err))
        return captured
    end

    it("R5. the target prompt and the die prompt both read ARCANE MIRRORING, not GRANTED ATTACK", function()
        answer_offer_with("X")
        Phases._action_attack("A", "E", "melee")
        assert.are.equal("action_granted_attack_target", pending_type())
        local text = hud_text_of(State.pending_decision)
        assert.is_string(text)
        assert.is_not_nil(text:find("ARCANE MIRRORING", 1, true), text)
        assert.is_nil(text:find("GRANTED ATTACK", 1, true), text)

        Combat._die_override = nil
        Combat._die_override_persist = false
        State.resolve_decision({ target_id = "A", attack_type = "melee" })
        assert.are.equal("die_roll", pending_type())
        assert.are.equal("player2", State.pending_decision.player_key)
        local die_text = hud_text_of(State.pending_decision)
        assert.is_not_nil(die_text:find("ARCANE MIRRORING", 1, true), die_text)
        State.resolve_decision(20)
        assert_swift_done("player2")
    end)
end)

-- =========================================================================
-- Verifier round (S57): the greens the mutation run exposed.
-- =========================================================================

describe("S57 CA-39 verifier: the covers the mutation run found missing", function()
    before_each(function()
        reset_all()
    end)

    local BOTH = { acc = 0, pow = "2/1", rng = 8, spd = 4, def = 3, hp = 20 }

    it("V1. a melee mirror paints ONLY melee-reachable enemies, not the ones the ally could merely shoot", function()
        unit("A", "player1", { 0, 1, 0 })
        unit("C", "player1", { 4, 1, 1 }) -- 4" from X: ranged reach only
        unit("E", "player2", { 0, 1, 1 })
        unit("X", "player2", { 0.5, 1, 1.5 }, { stats = BOTH }) -- melee A, ranged C
        Engagement.update()
        open_activation("A")
        give_mirror("player2")
        answer_offer_with("X")
        Phases._action_attack("A", "E", "melee")
        assert.are.equal("action_granted_attack_target", pending_type())
        local ids = {}
        for _, t in ipairs(State.pending_decision.context.targets) do
            ids[t.unit_id] = t.attack_type
        end
        assert.are.equal("melee", ids.A)
        assert.is_nil(ids.C, "C is in ranged reach only; a mirrored MELEE attack must not offer it")
        State.resolve_decision("decline")
        assert_swift_done("player2")
    end)

    it("V2. the swift's terminal is latched: a helper that continues twice completes the swift once", function()
        unit("A", "player1", { 0, 1, 0 })
        unit("X", "player2", { 10, 1, 10 })
        open_activation("A")
        give_mirror("player2")
        local captured
        Phases._prompt_granted_move = function(entry, continue)
            entry.skipped = true
            captured = continue
        end
        -- The resolver is called DIRECTLY with a raw resolver_done: through
        -- resolve_swift_effect the dispatcher's own once() would hide the
        -- latch under test (a replay driver that is not the dispatcher is the
        -- caller the local latch exists for).
        local tail = { n = 0 }
        local returned = SpellsSwift._swift_resolvers["arcane_mirroring"](
            Spells.DEFINITIONS["Arcane Mirroring"],
            { "X" },
            "player2",
            { actor_id = "A", action_type = "move", ap_cost = 1 },
            function()
                tail.n = tail.n + 1
            end
        )
        assert.is_true(returned)
        assert.is_function(captured, "the move helper must have been handed the terminal")
        assert.are.equal(0, tail.n)
        captured()
        captured()
        assert.are.equal(1, tail.n, "a double continue must not double-complete the swift")
    end)

    it(
        "V3. an ally that became illegal between the offer and the pick is refused at resolution, synchronously",
        function()
            unit("M", "player1", { 0, 1, 0 })
            unit("X", "player2", { 10, 1, 10 })
            open_activation("M")
            give_mirror("player2")
            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    State._decision_auto_resolver = nil
                    -- The board changes while the offer is up: X can no longer move.
                    State.units.X.stats = STATUE
                    return { card_name = "Arcane Mirroring", targets = { "X" } }
                end
                return nil
            end
            Phases._action_move("M", { 2, 1, 0 })
            assert.are.equal(
                "action_choose_action",
                pending_type(),
                "no mirror prompt may be raised for an illegal ally"
            )
            local n = 0
            for _, ga in ipairs(State.current_activation.granted_actions or {}) do
                if ga.mirror then
                    n = n + 1
                end
            end
            assert.are.equal(0, n, "no grant entry may be pushed for a refused mirror")
            assert.are.equal(0, ResolutionStack.depth())
        end
    )

    it("V4. the move window's callback is latched: a window that calls back twice resumes the mover once", function()
        unit("M", "player1", { 0, 1, 0 })
        open_activation("M")
        local resumes = 0
        local orig_resume = Phases._resume_after_move
        Phases._resume_after_move = function(...)
            resumes = resumes + 1
            return orig_resume(...)
        end
        local orig = SpellsSwift.check_timing_window
        SpellsSwift.check_timing_window = function(window_type, ctx, on_done)
            if window_type == "action_resolved" then
                on_done({ responded = false })
                on_done({ responded = false })
                return nil
            end
            return orig(window_type, ctx, on_done)
        end
        Phases._action_move("M", { 2, 1, 0 })
        assert.are.equal(1, resumes)
        assert.are.equal("action_choose_action", pending_type())
    end)
end)

describe("S57 CA-39 live round: the move and skill prompts name the card and the ally", function()
    before_each(function()
        reset_all()
    end)

    local function hud_text_of(d)
        local captured = nil
        local saved_set = _G.UI.setAttribute
        _G.UI.setAttribute = function(id, attr, value)
            if id == "enginePromptText" and attr == "text" then
                captured = value
            end
            if saved_set then
                return saved_set(id, attr, value)
            end
        end
        local ok, err = pcall(UI_Decision.show, d)
        _G.UI.setAttribute = saved_set
        assert(ok, "UI_Decision.show threw: " .. tostring(err))
        return captured
    end

    it("L1. the mirrored move prompt reads ARCANE MIRRORING, a plain granted move still GRANTED MOVE", function()
        unit("M", "player1", { 0, 1, 0 })
        unit("X", "player2", { 10, 1, 10 })
        open_activation("M")
        give_mirror("player2")
        answer_offer_with("X")
        Phases._action_move("M", { 2, 1, 0 })
        assert.are.equal("action_granted_move", pending_type())
        local text = hud_text_of(State.pending_decision)
        assert.is_not_nil(text:find("ARCANE MIRRORING", 1, true), text)
        assert.is_not_nil(text:find("X", 1, true), text)
        assert.is_nil(text:find("GRANTED MOVE", 1, true), text)
        State.resolve_decision("decline")
        assert_swift_done("player2")

        -- Control: Relentless Surge's shape, no label.
        local plain = { unit_id = "X", action = "move" }
        table.insert(State.current_activation.granted_actions, plain)
        Phases._prompt_granted_move(plain, function() end)
        assert.are.equal("action_granted_move", pending_type())
        local plain_text = hud_text_of(State.pending_decision)
        assert.is_not_nil(plain_text:find("GRANTED MOVE", 1, true), plain_text)
        State.resolve_decision("decline")
    end)

    it("L2. the lent-skill prompt names the ally and the card, not 'ally' and GRANTED SKILL", function()
        unit("H", "player1", { 0, 1, 0 }, { skills = { { name = "Heal", level = 2 } } })
        unit("W", "player1", { 3, 1, 0 })
        State.units.W.health = 5
        unit("X", "player2", { 10, 1, 10 }, { card_name = "Boneclaw Raider" })
        Engagement.update()
        open_activation("H")
        give_mirror("player2")
        answer_offer_with("X")
        Phases._action_skill("H", "Heal", { "W" })
        assert.are.equal("action_granted_ap_skill_target", pending_type())
        local text = hud_text_of(State.pending_decision)
        assert.is_not_nil(text:find("ARCANE MIRRORING", 1, true), text)
        assert.is_not_nil(text:find("Boneclaw Raider", 1, true), text)
        assert.is_not_nil(text:find("Heal", 1, true), text)
        assert.is_nil(text:find("GRANTED SKILL", 1, true), text)
        assert.is_nil(text:find("— ally —", 1, true), text)
        State.resolve_decision("cancel")
        assert_swift_done("player2")
    end)

    it("L3. a plain granted skill prompt now names the ally too (it used to say 'ally')", function()
        unit("A", "player1", { 0, 1, 0 })
        unit("G", "player1", { 6, 1, 0 }, { card_name = "Grave Warden", skills = { { name = "Heal", level = 1 } } })
        unit("W", "player1", { 8, 1, 0 })
        State.units.W.health = 5
        open_activation("A")
        local entry = { unit_id = "G", action = "ap_action", ap_budget = 1 }
        table.insert(State.current_activation.granted_actions, entry)
        Phases._prompt_granted_ap_skill_target(
            "G",
            "Heal",
            APSkills.DEFINITIONS["Heal"],
            entry,
            function() end,
            function() end
        )
        assert.are.equal("action_granted_ap_skill_target", pending_type())
        local text = hud_text_of(State.pending_decision)
        assert.is_not_nil(text:find("GRANTED SKILL", 1, true), text)
        assert.is_not_nil(text:find("Grave Warden", 1, true), text)
        State.resolve_decision("cancel")
    end)
end)
