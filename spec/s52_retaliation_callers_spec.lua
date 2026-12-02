-- S52 Stage 1 -- the two dead retaliation callers + the eligibility filter.
-- Audit rows CA-13/24 (a charge never provoked), CA-25 (skills never provoked)
-- and CA-27 (ineligible retaliators swung anyway) in
-- docs/architecture/stage2_completeness_audit.md.
--
-- Examples 1-7c, 8b, 12a/12b/12d, 13a and 15a/15b drive the Phases flow
-- (Phases._action_charge_execute, Phases._action_skill, the Reforge picker,
-- the granted-AP sub-activation) with real engagement and real free hits.
-- Examples 8, 9, 10, 11, 12c, 13b, 13c, 14 and 16a/16b are unit-level: they
-- call APSkills / Engagement / Combat / Actions / UI_Decision directly.
-- Most examples pin the d20 with Combat._die_override; the two "production
-- die routing" examples (15a/15b) clear it and answer the real die prompts.
-- Spies wrap and call through, with two named stand-ins: example 5 pushes the
-- charger with a bare synchronous on_attack_hit_pre_damage handler in place of
-- the real Knockback continuation + prompt, and 7b replaces the Bridge dock
-- with a counting stub that does not call through.
--
-- THE CALLER WALK FOR THE NEWLY-LIVE CASTER-KILLED ARM (CA-25). Before S52,
-- `"skill"` was not in engagement.lua's _retaliation_actions, so
-- APSkills.use_skill / use_skill_from_grant's `{ valid = true, cancelled = true }`
-- arm had no route at all. Unreachable made reachable is new code; each caller:
--   * Phases._action_skill -> its callback runs _handoff_if_activation_ended
--     (process_defeat already nil'd current_activation), which hands the seat
--     over ONCE and returns -- nothing re-prompts the dead caster.
--   * the Reforge picker (phases.lua, the direct APSkills.use_skill call) ->
--     result.valid is true so it takes the success arm; `landed` is false
--     (nothing was appended), so no card is docked; `had_activation` and a nil
--     activation route it to _action_after_activation(owner, { queue = true }).
--   * Actions.execute_granted_ap_action -> use_skill_from_grant -> the granted
--     drain's continuation. The GRANTED ally dies, the active unit's activation
--     is untouched, step() sees the ally gone and closes the grant with ONE
--     continue(). cancelled=true is "fired with a null payoff": no refund.
--   * AP refund in both wrappers keys on `valid == false` only -- a cancelled
--     result keeps the spend.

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

-- Free hit stats: a feather (1 dmg on a crit) and a hammer (6 dmg on a crit).
local FEATHER = { acc = 0, pow = "1/0", rng = 0, spd = 4, def = 3, hp = 20 }
local HAMMER = { acc = 0, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 20 }
local SOLDIER = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 20 }

---@param id string
---@param owner string
---@param pos table
---add_test_unit gives every unit guid "guid_<id>"; the mock's
---getObjectFromGUID answers every guid, so standee snaps DO run here.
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

---Wrap Combat.resolve_retaliation: record each call, call through.
local function spy_retaliation(log)
    local orig = Combat.resolve_retaliation
    Combat.resolve_retaliation = function(r, t, cb, kind)
        table.insert(log, { retaliator = r, target = t, kind = kind, tag = "free_hit" })
        return orig(r, t, cb, kind)
    end
end

---Wrap Phases._action_after_activation: count + record owners, call through.
local function spy_handoff()
    local spy = { calls = 0, owners = {} }
    local orig = Phases._action_after_activation
    Phases._action_after_activation = function(pk, opts)
        spy.calls = spy.calls + 1
        table.insert(spy.owners, pk)
        return orig(pk, opts)
    end
    return spy
end

---Wrap getObjectFromGUID so every standee records its setPositionSmooth
---target (the S50 snap-back spec shape). Restored by _tts_mock.restore().
local function capture_snaps()
    local smooth = {}
    local saved_get = getObjectFromGUID
    _G.getObjectFromGUID = function(guid) -- luacheck: ignore 122
        local obj = saved_get(guid)
        if obj then
            obj.setPositionSmooth = function(p)
                smooth[guid] = p
            end
        end
        return obj
    end
    return smooth
end

---Wrap Phases._prompt_action: count, call through.
local function count_prompts()
    local spy = { calls = 0 }
    local orig = Phases._prompt_action
    Phases._prompt_action = function(opts)
        spy.calls = spy.calls + 1
        return orig(opts)
    end
    return spy
end

---Wrap Actions.perform_attack: record (attacker, target), call through.
local function spy_attacks()
    local log = {}
    local orig = Actions.perform_attack
    Actions.perform_attack = function(a, t, kind, cb, opts)
        table.insert(log, { attacker = a, target = t, kind = kind })
        return orig(a, t, kind, cb, opts)
    end
    return log
end

-- =========================================================================
-- B. CA-13 / CA-24 -- a charge provokes the engagement-leaving free hit
-- =========================================================================

describe("S52 CA-13: a charge provokes a free hit from the units it leaves", function()
    before_each(function()
        reset_all()
    end)

    ---A (p1) engaged with E (p2) at rim 0.5"; F (p2) 5.5" rim away on +x.
    local function charge_fixture(a_opts, e_stats)
        unit("A", "player1", { 0, 1, 0 }, a_opts)
        unit("E", "player2", { 0, 1, 2 }, { stats = e_stats or FEATHER })
        unit("F", "player2", { 7, 1, 0 })
    end

    it("1. a charge away from E draws exactly one free hit from E, then completes against F", function()
        charge_fixture()
        Engagement.update()
        assert.is_true(Engagement.is_engaged_with("A", "E"), "PRECONDITION: A is engaged with E")
        assert.is_false(Engagement.is_engaged_with("A", "F"), "PRECONDITION: A is not engaged with F")
        open_activation("A")
        local log = {}
        spy_retaliation(log)
        local attacks = spy_attacks()

        Phases._action_charge_execute("A", "F", { 5, 1, 0 })

        assert.are.equal(1, #log, "exactly one free hit")
        assert.are.equal("E", log[1].retaliator)
        assert.are.equal("A", log[1].target)
        assert.are.equal("free_hit", log[1].kind)
        assert.are.equal(19, State.units.A.health, "E's crit landed (1 dmg) before the move")
        -- The charge completed: A moved and the bundled melee attack hit F.
        assert.are.same({ 5, 1, 0 }, State.units.A.position)
        assert.are.equal(1, #attacks, "the bundled attack ran once")
        assert.are.equal("F", attacks[1].target)
        assert.is_true(State.units.F.health < 20, "the bundled attack resolved against F")
    end)

    it("2. a stale pair set cannot smuggle an already-engaged target past validation (§6.4 step 2)", function()
        -- §6.4 step 2: a unit cannot charge a target it is already engaged
        -- with. validate_charge reads _engaged_pairs, so before the S52 fix
        -- round a STALE pair set let such a charge validate, spend 2 AP, and
        -- then filter the target out of the free hits. _action_charge_execute
        -- now refreshes engagement BEFORE validation, so the charge is refused
        -- with no AP spent and no free hit. Consequence: the `target_id` filter
        -- after check_retaliation has NO reachable route left (belt and
        -- braces); this example pins the refusal that replaced it.
        unit("A", "player1", { 0, 1, 0 })
        unit("E", "player2", { 0, 1, 2 }, { stats = FEATHER })
        Engagement.update()
        open_activation("A")
        unit("T", "player2", { 2.2, 1, 0 }, { stats = FEATHER })
        assert.is_false(Engagement.is_engaged_with("A", "T"), "PRECONDITION: the pair is stale")
        local log = {}
        spy_retaliation(log)
        local lines = capture_prints()

        Phases._action_charge_execute("A", "T", { 0.5, 1, -0.2 })

        assert.are.equal(1, count_lines(lines, "already engaged with target"), "refused as already engaged")
        assert.are.equal(2, State.current_activation.ap, "no AP spent")
        assert.are.equal(0, #log, "no free hit -- the charge never happened")
        assert.are.same({ 0, 1, 0 }, State.units.A.position)
        assert.is_falsy(State.current_activation.charged_this_activation)
    end)

    it("3. a charger killed by the free hit hands off once and never swings at F", function()
        charge_fixture({ health = 1, max_health = 1 }, HAMMER)
        Engagement.update()
        open_activation("A")
        local handoff = spy_handoff()
        local attacks = spy_attacks()

        Phases._action_charge_execute("A", "F", { 5, 1, 0 })

        assert.is_nil(State.units.A, "OUTCOME: the free hit killed the charger")
        assert.is_nil(State.current_activation)
        assert.are.equal(1, handoff.calls, "_action_after_activation fires exactly once")
        assert.are.equal("player1", handoff.owners[1], "with the CHARGER's seat")
        assert.are.equal(0, #attacks, "no attack on F")
        assert.are.equal(20, State.units.F.health)
        assert.are.equal("action_select_unit", State.pending_decision and State.pending_decision.type)
        assert.are.equal("player2", State.pending_decision.player_key)
    end)

    -- S139 (owner, 2026-11-16): "It doesnt take free hit, charge first part is
    -- still movement" -- overrides R-S52-3 (which had the charge provoke).
    it("4a. Nimble exempts a charge too: no free hit from E, and the charge still attacks F", function()
        charge_fixture({ skills = { { name = "Nimble", level = 1 } } })
        Engagement.update()
        assert.is_truthy(EffectRegistry.has_skill("A", "Nimble"), "PRECONDITION")
        open_activation("A")
        local log = {}
        spy_retaliation(log)
        local attacks = spy_attacks()

        Phases._action_charge_execute("A", "F", { 5, 1, 0 })

        assert.are.equal(0, #log)
        assert.are.equal(1, #attacks, "the charge's own attack on F still happens")
    end)

    it("4b. a Frenzied-compelled charge provokes", function()
        -- Frenzied compels only an UNENGAGED unit (actions.lua snapshots
        -- `not Engagement.is_engaged` at begin_activation), so a compelled
        -- charger can be engaged only when that snapshot read stale pairs.
        -- That is the route built here -- the free hit is owed regardless.
        charge_fixture({ skills = { { name = "Frenzied", level = 1 } } })
        Engagement.reset()
        open_activation("A")
        assert.is_true(State.current_activation.frenzied_must_charge, "PRECONDITION: compelled")
        local log = {}
        spy_retaliation(log)

        Phases._action_charge_execute("A", "F", { 5, 1, 0 })

        assert.are.equal(1, #log)
        assert.are.equal("E", log[1].retaliator)
        assert.is_true(State.current_activation.charged_this_activation)
    end)

    it("5. R-S52-1: a free hit that pushes the charger interrupts the charge (AP kept spent)", function()
        charge_fixture()
        -- N sits 1.3" rim from A's origin (not engaged) but 0.3" rim from the
        -- push spot {0,1,-1}: only a post-push engagement refresh pairs them.
        unit("N", "player2", { 0, 1, -2.8 })
        Engagement.update()
        assert.is_false(Engagement.is_engaged_with("A", "N"), "PRECONDITION: A is not engaged with N")
        open_activation("A")
        -- Production enters charge mode first (main.lua's Charge button).
        Phases._action_mode = "charge"
        assert.are.equal("charge", Phases._action_mode, "PRECONDITION: in charge mode")
        local smooth = capture_snaps()
        local lines = capture_prints()
        -- A Knockback-shaped pre-damage push on the free hit.
        Events.on("on_attack_hit_pre_damage", function(data)
            if data.free_hit and data.target_id == "A" and State.units.A then
                State.units.A.position = { 0, 1, -1 }
            end
        end, { source_id = "s52_push" })
        local attacks = spy_attacks()
        local prompts = count_prompts()

        Phases._action_charge_execute("A", "F", { 5, 1, 0 })

        assert.are.equal(1, count_lines(lines, "Charge interrupted"), "one interruption line")
        assert.is_false(State.current_activation.is_charging)
        assert.is_true(State.current_activation.charged_this_activation, "the obligation stays discharged")
        assert.are.equal(0, State.current_activation.ap, "the 2 AP stay spent")
        assert.are.same({ 0, 1, -1 }, State.units.A.position, "A stays at the push spot, not the drop point")
        assert.are.same({ 0, 1, -1 }, smooth[State.units.A.guid], "the standee snaps to the push spot")
        assert.is_true(Engagement.is_engaged_with("A", "N"), "engagement recomputed from the post-push geometry")
        assert.are.equal(0, #attacks, "no bundled attack")
        assert.are.equal(20, State.units.F.health)
        assert.are.equal(1, prompts.calls, "the action menu is raised once")
        assert.is_nil(Phases._action_mode, "charge mode is left")
    end)

    -- ---------------------------------------------------------------------
    -- F2 (fix round): a unit that cannot melee cannot declare a charge
    -- ---------------------------------------------------------------------

    it("12a. a null-stat (Shriekers) charger is refused before any AP is spent", function()
        unit("S", "player1", { 0, 1, 0 }, { card_name = "Murder of Shriekers", stats = SOLDIER })
        unit("F", "player2", { 7, 1, 0 })
        Engagement.update()
        open_activation("S")
        local res = Movement.validate_charge("S", "F")
        assert.is_false(res.valid)
        assert.are.equal("cannot charge: unit has no melee stats", res.reason)
        local smooth = capture_snaps()
        local prompts = count_prompts()
        local attacks = spy_attacks()

        Phases._action_charge_execute("S", "F", { 5, 1, 0 })

        assert.are.equal(2, State.current_activation.ap, "no AP spent")
        assert.are.same({ 0, 1, 0 }, State.units.S.position, "no move")
        assert.are.same({ 0, 1, 0 }, smooth[State.units.S.guid], "the standee snaps back")
        assert.are.equal(1, prompts.calls, "the action menu is re-raised")
        assert.are.equal(0, #attacks)
        assert.is_falsy(State.current_activation.charged_this_activation)
    end)

    it("15a. production die routing: the free hit is E's owner's die, THEN the charge's own die", function()
        charge_fixture()
        Engagement.update()
        open_activation("A")
        Combat._die_override = nil
        Combat._die_override_persist = false

        Phases._action_charge_execute("A", "F", { 5, 1, 0 })

        -- S52 Stage 2 (CA-26): E's seat is first asked whether to take the hit.
        local d = State.pending_decision
        assert.are.equal("retaliation_offer", d and d.type, "the forfeit offer comes first")
        assert.are.equal("player2", d.player_key, "on the RETALIATOR's seat")
        State.resolve_decision({ retaliate = true })

        d = State.pending_decision
        assert.are.equal("die_roll", d and d.type, "the free hit's die prompt is live")
        assert.are.equal("player2", d.player_key, "on the RETALIATOR's seat")
        assert.are.equal("free_hit", d.context and d.context.reason)
        assert.are.same({ 0, 1, 0 }, State.units.A.position, "A has NOT moved yet")

        State.resolve_decision(2) -- 2 + 0 vs def 3: a graze, FEATHER grazes for 0

        d = State.pending_decision
        assert.are.equal("die_roll", d and d.type, "the charge's own die prompt follows")
        assert.are.equal("player1", d.player_key, "on the CHARGER's seat")
        assert.are.equal("charge", d.context and d.context.reason)
        assert.are.same({ 5, 1, 0 }, State.units.A.position, "A moved to the drop point")
        assert.is_true(Movement.is_within("A", "F", Config.MELEE_RANGE), "A is adjacent to F")

        State.resolve_decision(20)

        assert.is_true(State.units.F.health < 20, "the bundled attack resolved against F")
    end)

    it("12b. a Ranged Only charger is refused before any AP is spent", function()
        unit("R", "player1", { 0, 1, 0 }, { skills = { { name = "Ranged Only", level = 1 } } })
        unit("F", "player2", { 7, 1, 0 })
        Engagement.update()
        open_activation("R")
        local res = Movement.validate_charge("R", "F")
        assert.is_false(res.valid)
        assert.are.equal("cannot charge: unit can only perform ranged attacks", res.reason)
        local smooth = capture_snaps()
        local prompts = count_prompts()

        Phases._action_charge_execute("R", "F", { 5, 1, 0 })

        assert.are.equal(2, State.current_activation.ap, "no AP spent")
        assert.are.same({ 0, 1, 0 }, State.units.R.position, "no move")
        assert.are.same({ 0, 1, 0 }, smooth[State.units.R.guid], "the standee snaps back")
        assert.are.equal(1, prompts.calls)
    end)

    it("12c. the Charge mode button is not offered to a unit that cannot melee", function()
        unit("S", "player1", { 0, 1, 0 }, { card_name = "Murder of Shriekers", stats = SOLDIER })
        unit("R", "player1", { 0, 1, 4 }, { skills = { { name = "Ranged Only", level = 1 } } })
        unit("P", "player1", { 0, 1, 8 })
        local attrs = {}
        _G.UI.setAttribute = function(id, k, v)
            attrs[id] = attrs[id] or {}
            attrs[id][k] = v
        end
        local function charge_offered(uid)
            attrs = {}
            UI_Decision._show_action_choose_action({
                type = "action_choose_action",
                player_key = "player1",
                context = { card_name = uid, ap = 2, unit_id = uid },
            })
            return attrs.enginePromptModeCharge and attrs.enginePromptModeCharge.active
        end
        assert.are.equal("false", charge_offered("S"))
        assert.are.equal("false", charge_offered("R"))
        assert.are.equal("true", charge_offered("P"), "a plain unit is still offered Charge")
    end)

    it("12d. a Frenzied unit that cannot melee is not compelled to charge (a plain move is accepted)", function()
        unit("S", "player1", { 0, 1, 0 }, {
            card_name = "Murder of Shriekers",
            stats = SOLDIER,
            skills = { { name = "Frenzied", level = 1 } },
        })
        unit("F", "player2", { 7, 1, 0 })
        Engagement.update()
        assert.is_truthy(EffectRegistry.has_skill("S", "Frenzied"), "PRECONDITION")
        open_activation("S")
        assert.is_false(State.current_activation.frenzied_must_charge, "not compelled: it cannot charge")
        assert.is_false(Actions.frenzied_charge_required("S"))
        Phases._prompt_action()
        assert.are.equal("action_choose_action", State.pending_decision and State.pending_decision.type)

        State.resolve_decision({ action = "move", destination = { 1, 1, 0 } })

        assert.are.same({ 1, 1, 0 }, State.units.S.position, "the move was accepted")
    end)

    -- ---------------------------------------------------------------------
    -- F1 (fix round): Brutal Charge is the CHARGER's +2 POW, applied once
    -- ---------------------------------------------------------------------

    it("13a. an OPPONENT's Brutal Charge does not boost the free hit against my charge", function()
        EffectRegistry.register_legacy("player2", "Brutal Charge")
        charge_fixture()
        Engagement.update()
        open_activation("A")

        Phases._action_charge_execute("A", "F", { 5, 1, 0 })

        assert.are.equal(19, State.units.A.health, "E's crit is the plain 1/0 crit: 1 damage, no +2")
    end)

    it("13b. the holder's own charge: crit = hit + graze + 2 (once), hit = hit + 2", function()
        -- Read through Combat.resolve_attack under the charger's charging
        -- activation (the flow's bundled attack would also raise Brutal
        -- Charge's Knockback 5 prompt, which is not what this is about).
        EffectRegistry.register_legacy("player1", "Brutal Charge")
        unit("A", "player1", { 0, 1, 0 }, { stats = HAMMER })
        -- F's own stats table (the def bump below must not leak into SOLDIER).
        unit("F", "player2", { 0, 1, 2 }, { stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 20 } })
        State.current_activation = { unit_id = "A", is_charging = true }
        assert.are.equal(8, Combat.resolve_attack("A", "F", "melee", 20).damage, "crit 4 + 2 + 2 (not 10)")
        assert.are.equal(6, Combat.resolve_attack("A", "F", "melee", 10).damage, "hit 4 + 2")
        State.units.F.stats.def = 30
        assert.are.equal(4, Combat.resolve_attack("A", "F", "melee", 10).damage, "graze 2 + 2")
        State.current_activation = nil
        assert.are.equal(6, Combat.resolve_attack("A", "F", "melee", 20).damage, "not charging: plain crit 4 + 2")
    end)

    it("13c. the holder's NON-charging unit gets no bonus during the holder's charge", function()
        EffectRegistry.register_legacy("player1", "Brutal Charge")
        unit("A", "player1", { 0, 1, 0 }, { stats = HAMMER })
        unit("B", "player1", { 0, 1, 8 }, { stats = HAMMER })
        State.current_activation = { unit_id = "A", is_charging = true }
        assert.are.equal(2, Combat.effective_stat("A", "pow_mod"), "the charger: +2 on pow_mod")
        assert.are.equal(4, Combat.effective_stat("A", "pow_hit"), "pow_hit itself is untouched")
        assert.are.equal(0, Combat.effective_stat("B", "pow_mod"), "a non-charging ally: nothing")
        assert.are.equal(4, Combat.effective_stat("B", "pow_hit"))
        assert.are.equal(2, Combat.effective_stat("B", "pow_graze"))
        State.current_activation = nil
    end)
end)

-- =========================================================================
-- A. CA-25 -- skills that say they provoke, provoke
-- =========================================================================

describe("S52 CA-25: provokes_retaliation skills draw the free hit", function()
    before_each(function()
        reset_all()
    end)

    it("6a. Heal while engaged: the free hit resolves BEFORE the heal", function()
        unit("H", "player1", { 0, 1, 0 }, { skills = { { name = "Heal", level = 2 } } })
        unit("W", "player1", { 3, 1, 0 })
        State.units.W.health = 5
        unit("E", "player2", { 0, 1, 2 }, { stats = FEATHER })
        Engagement.update()
        open_activation("H")
        local order = {}
        spy_retaliation(order)
        local orig_recover = Combat.recover_health
        Combat.recover_health = function(uid, n, ...)
            table.insert(order, { tag = "heal", target = uid })
            return orig_recover(uid, n, ...)
        end

        Phases._action_skill("H", "Heal", { "W" })

        assert.are.equal(2, #order, "one free hit, one heal")
        assert.are.equal("free_hit", order[1].tag)
        assert.are.equal("E", order[1].retaliator)
        assert.are.equal("heal", order[2].tag)
        assert.are.equal(7, State.units.W.health)
    end)

    it("6b. Teleport while engaged provokes", function()
        unit("T", "player1", { 0, 1, 0 }, { skills = { { name = "Teleport", level = 1 } } })
        unit("E", "player2", { 0, 1, 2 }, { stats = FEATHER })
        Engagement.update()
        open_activation("T")
        local log = {}
        spy_retaliation(log)

        Phases._action_skill("T", "Teleport", { { 6, 1, 6 } })

        assert.are.equal(1, #log)
        assert.are.equal("E", log[1].retaliator)
        assert.are.equal("T", log[1].target)
    end)

    it("7a. a caster killed by the free hit: cancelled result, no refund, ONE hand-off", function()
        unit("H", "player1", { 0, 1, 0 }, { skills = { { name = "Heal", level = 2 } }, health = 1, max_health = 1 })
        unit("W", "player1", { 3, 1, 0 })
        State.units.W.health = 5
        unit("E", "player2", { 0, 1, 2 }, { stats = HAMMER })
        Engagement.update()
        open_activation("H")
        local handoff = spy_handoff()
        local results = {}
        local orig_use = APSkills.use_skill
        APSkills.use_skill = function(u, s, t, cb)
            return orig_use(u, s, t, function(r)
                table.insert(results, r)
                cb(r)
            end)
        end

        Phases._action_skill("H", "Heal", { "W" })

        assert.is_nil(State.units.H, "OUTCOME: the free hit killed the healer")
        assert.are.equal(1, #results)
        assert.is_true(results[1].valid)
        assert.is_true(results[1].cancelled)
        assert.are.equal(5, State.units.W.health, "the heal never resolved")
        assert.is_nil(State.current_activation)
        assert.are.equal(1, handoff.calls, "the hand-off fires exactly once")
        assert.are.equal("player1", handoff.owners[1])
        assert.are.equal("action_select_unit", State.pending_decision and State.pending_decision.type)
        assert.are.equal("player2", State.pending_decision.player_key, "nothing re-prompts the dead caster")
    end)

    it("7b. the Reforge picker: a caster killed by the free hit docks nothing and hands off", function()
        local ITEM = "S52 Blade"
        _G.CARD_DB[ITEM] = { name = ITEM, card_type = "attachment", rank = "basic", echo_cost = 2, skills = {} }
        unit("R", "player1", { 0, 1, 0 }, { skills = { { name = "Reforge", level = 1 } }, health = 1, max_health = 1 })
        unit("Y", "player1", { 3, 1, 0 })
        unit("E", "player2", { 0, 1, 2 }, { stats = HAMMER })
        Engagement.update()
        open_activation("R")
        State.players.player1.discard = { ITEM }
        local handoff = spy_handoff()
        local docks = 0
        Bridge.move_card_from_discard_to_attachment_slot = function()
            docks = docks + 1
            return true, "guid_x"
        end

        Phases._prompt_skill_reforge_target("R", "Reforge", ITEM)
        assert.are.equal("action_select_skill_reforge_target", State.pending_decision.type, "PRECONDITION")
        State.resolve_decision({ target_id = "Y", confirmed = true })

        assert.is_nil(State.units.R, "OUTCOME: the free hit killed the caster")
        assert.are.same({}, State.units.Y.attachments, "nothing equipped")
        assert.are.equal(0, docks, "nothing docked")
        -- (the dead caster's own card joins it there)
        assert.are.equal(ITEM, State.players.player1.discard[1], "the item stays in the discard")
        assert.are.equal(1, handoff.calls)
        assert.are.equal("player1", handoff.owners[1])
    end)

    it("7c. the granted path: the GRANTED ally dies, the drain continues once, no refund", function()
        unit("C", "player1", { 0, 1, 10 })
        unit("G", "player1", { 0, 1, 0 }, { skills = { { name = "Heal", level = 1 } }, health = 1, max_health = 1 })
        -- AMENDED S123 (owner ruling 2026-11-15): Heal at RNG 0 reaches nearby
        -- (1"), not 6" -- W moved from x = 3 into reach (rim 0.3").
        unit("W", "player1", { 1.8, 1, 0 })
        State.units.W.health = 5
        unit("E", "player2", { 0, 1, 2 }, { stats = HAMMER })
        Engagement.update()
        open_activation("C")
        local act = State.current_activation
        local ap_before = act.ap
        local entry = { unit_id = "G", action = "ap_action", ap_budget = 2 }
        table.insert(act.granted_actions, entry)
        local continues = 0

        Phases._run_granted_ap_action(entry, function()
            continues = continues + 1
        end)
        assert.are.equal("action_granted_ap_choose", State.pending_decision.type, "PRECONDITION")
        State.resolve_decision({ action = "skill", skill_name = "Heal" })
        assert.are.equal("action_granted_ap_skill_target", State.pending_decision.type, "PRECONDITION")
        State.resolve_decision({ target_id = "W" })

        assert.is_nil(State.units.G, "OUTCOME: the free hit killed the granted ally")
        assert.are.equal(act, State.current_activation, "the active unit's activation is untouched")
        assert.are.equal(ap_before, act.ap, "the active unit's AP is untouched")
        assert.are.equal(1, entry.ap_budget, "the 1-AP Heal stays debited from the grant (no refund)")
        assert.are.equal(1, continues, "the granted drain continues exactly once")
        assert.are.equal(5, State.units.W.health)
    end)

    it("8. the skill path refreshes engagement before asking who retaliates", function()
        unit("H", "player1", { 0, 1, 0 }, { skills = { { name = "Heal", level = 2 } } })
        unit("W", "player1", { 3, 1, 0 })
        unit("E", "player2", { 0, 1, 2 }, { stats = FEATHER })
        -- No Engagement.update(): the pair set is stale (empty).
        open_activation("H")
        assert.is_false(Engagement.is_engaged_with("H", "E"), "PRECONDITION: stale")
        local log = {}
        spy_retaliation(log)

        APSkills.use_skill("H", "Heal", { "W" }, function() end)

        assert.are.equal(1, #log, "the refresh found E")
        assert.are.equal("E", log[1].retaliator)
    end)

    it("8b. the GRANT path refreshes engagement before asking who retaliates", function()
        unit("C", "player1", { 0, 1, 10 })
        unit("G", "player1", { 0, 1, 0 }, { skills = { { name = "Heal", level = 1 } } })
        -- AMENDED S123 (owner ruling 2026-11-15): Heal at RNG 0 reaches nearby
        -- (1"), not 6" -- W moved from x = 3 into reach (rim 0.3").
        unit("W", "player1", { 1.8, 1, 0 })
        State.units.W.health = 5
        unit("E", "player2", { 0, 1, 2 }, { stats = FEATHER })
        -- No Engagement.update(): the pair set is stale (empty).
        open_activation("C")
        assert.is_false(Engagement.is_engaged_with("G", "E"), "PRECONDITION: stale")
        local act = State.current_activation
        local entry = { unit_id = "G", action = "ap_action", ap_budget = 2 }
        table.insert(act.granted_actions, entry)
        local log = {}
        spy_retaliation(log)

        Phases._run_granted_ap_action(entry, function() end)
        assert.are.equal("action_granted_ap_choose", State.pending_decision.type, "PRECONDITION")
        State.resolve_decision({ action = "skill", skill_name = "Heal" })
        assert.are.equal("action_granted_ap_skill_target", State.pending_decision.type, "PRECONDITION")
        State.resolve_decision({ target_id = "W" })

        assert.are.equal(1, #log, "the grant path's refresh found E")
        assert.are.equal("E", log[1].retaliator)
        assert.are.equal("G", log[1].target)
    end)

    it("14. Curse provokes: one free hit, then the echo drain", function()
        unit("C", "player1", { 0, 1, 0 }, { skills = { { name = "Curse", level = 3 } } })
        unit("E", "player2", { 0, 1, 2 }, { stats = FEATHER })
        unit("E2", "player2", { 3, 1, 0 })
        Engagement.update()
        State.players.player2.echo = 5
        open_activation("C")
        local log = {}
        spy_retaliation(log)

        APSkills.use_skill("C", "Curse", {}, function() end)

        assert.are.equal(1, #log, "Curse provokes")
        assert.are.equal("E", log[1].retaliator)
        assert.are.equal(19, State.units.C.health, "E's crit landed")
        assert.are.equal(3, State.players.player2.echo, "and the curse still drained 2")
    end)

    it("15b. production die routing: Heal while engaged waits on E's owner's die", function()
        unit("H", "player1", { 0, 1, 0 }, { skills = { { name = "Heal", level = 2 } } })
        unit("W", "player1", { 3, 1, 0 })
        State.units.W.health = 5
        unit("E", "player2", { 0, 1, 2 }, { stats = FEATHER })
        Engagement.update()
        open_activation("H")
        Combat._die_override = nil
        Combat._die_override_persist = false

        Phases._action_skill("H", "Heal", { "W" })

        -- S52 Stage 2 (CA-26): E's seat is first asked whether to take the hit.
        local d = State.pending_decision
        assert.are.equal("retaliation_offer", d and d.type, "the forfeit offer comes first")
        assert.are.equal("player2", d.player_key, "on the RETALIATOR's seat")
        assert.are.equal(5, State.units.W.health, "the heal waits on the offer too")
        State.resolve_decision({ retaliate = true })

        d = State.pending_decision
        assert.are.equal("die_roll", d and d.type, "the free hit's die prompt is live")
        assert.are.equal("player2", d.player_key, "on the RETALIATOR's seat")
        assert.are.equal("free_hit", d.context and d.context.reason)
        assert.are.equal(5, State.units.W.health, "the heal has not resolved yet")

        State.resolve_decision(2) -- 2 + 0 vs def 3: a graze, FEATHER grazes for 0

        assert.are.equal(7, State.units.W.health, "the heal resolved after the free hit")
        assert.are.equal(20, State.units.H.health)
    end)
end)

-- =========================================================================
-- C. CA-27 -- only a unit that could melee the actor gets a free hit
-- =========================================================================

describe("S52 CA-27: ineligible retaliators are filtered", function()
    before_each(function()
        reset_all()
    end)

    it("9. Ranged Only and null-stat engaged enemies are dropped; a plain one is kept", function()
        unit("A", "player1", { 0, 1, 0 })
        unit("ARCHER", "player2", { 2, 1, 0 }, { skills = { { name = "Ranged Only", level = 1 } } })
        unit("SHRIEK", "player2", { -2, 1, 0 }, { card_name = "Murder of Shriekers" })
        unit("PLAIN", "player2", { 0, 1, 2 })
        Engagement.update()
        assert.are.equal(3, #Engagement.get_engaged_enemies("A"), "PRECONDITION: all three engaged")

        assert.are.same({ "PLAIN" }, Engagement.get_retaliators("A", "move"))
        assert.are.same({ "PLAIN" }, Engagement.check_retaliation("A", "ranged_attack").retaliators)
    end)

    it("10. validate_melee_attack refuses a null-stat CARD_DB unit and accepts a normal one", function()
        unit("SHRIEK", "player1", { 0, 1, 0 }, { card_name = "Murder of Shriekers" })
        unit("KNIGHT", "player1", { 0, 1, 4 }, { card_name = "Knight of Astaris" })
        unit("FOE", "player2", { 0, 1, 2 })
        local r = Combat.validate_melee_attack("SHRIEK", "FOE")
        assert.is_false(r.valid)
        assert.are.equal("unit has no melee stats", r.reason)
        assert.is_true(Combat.validate_melee_attack("KNIGHT", "FOE").valid)
        -- Totem / Penitent share the shape.
        State.units.SHRIEK.card_name = "Primal Totem"
        assert.are.equal("unit has no melee stats", Combat.validate_melee_attack("SHRIEK", "FOE").reason)
        State.units.SHRIEK.card_name = "Revalis Penitent"
        assert.are.equal("unit has no melee stats", Combat.validate_melee_attack("SHRIEK", "FOE").reason)
    end)

    it("11. S121: a RANGED Counterattack defender does NOT retaliate at 6 inches (melee reach only)", function()
        -- S121: July 2026 RB p13 "Retaliation is a melee attack that is performed as a reaction to certain actions
        -- performed by engaged enemies."; RB p27 "Retaliation: A reactive melee attack." The January ranged-defender-
        -- at-its-RNG clause has no July source.
        unit("ATK", "player1", { 6, 1, 0 }, { stats = { acc = 0, pow = "1/0", rng = 8, spd = 4, def = 3, hp = 20 } })
        unit("DEF", "player2", { 0, 1, 0 }, {
            stats = { acc = 0, pow = "3/1", rng = 8, spd = 4, def = 30, hp = 20 },
            skills = { { name = "Counterattack", level = 1 } },
        })
        Engagement.update()
        open_activation("ATK")
        local log = {}
        spy_retaliation(log)

        Actions.perform_attack("ATK", "DEF", "ranged", function() end)

        assert.are.equal(0, #log, "6 inches is outside the defender's 1-inch melee reach")
        assert.are.equal(20, State.units.ATK.health)
    end)

    ---ATK (p1) melees a p2 Counterattack defender DEF at rim 0.5".
    local function counterattack_fixture(def_card_name, def_pow)
        unit("ATK", "player1", { 0, 1, 0 }, { stats = FEATHER })
        unit("DEF", "player2", { 0, 1, 2 }, {
            card_name = def_card_name,
            stats = { acc = 0, pow = def_pow, rng = 0, spd = 8, def = 30, hp = 20 },
            skills = { { name = "Counterattack", level = 1 } },
        })
        Engagement.update()
        open_activation("ATK")
    end

    it("16a. F3: a null-stat (Shriekers) Counterattack defender is never queued -- no die", function()
        counterattack_fixture("Murder of Shriekers", "0/0")
        local log = {}
        spy_retaliation(log)
        local rolls = 0
        local orig_roll = Combat.roll_die
        Combat.roll_die = function(pk, cb, ctx)
            rolls = rolls + 1
            return orig_roll(pk, cb, ctx)
        end

        Actions.perform_attack("ATK", "DEF", "melee", function() end)

        assert.are.equal(0, #log, "no retaliation queued for a unit that cannot melee")
        assert.are.equal(1, rolls, "only the attacker's own die was rolled")
    end)

    ---Trial of Stone (fix round 2): caster C, ally AL (p1), defender D (p2).
    ---Returns the roll log ({player_key, reason}); every die answers 18.
    local function trial_fixture(ally_card, def_card)
        unit("C", "player1", { 0, 1, 10 })
        unit("AL", "player1", { 3, 1, 0 }, { card_name = ally_card })
        unit("D", "player2", { 3, 1, 2 }, {
            card_name = def_card,
            stats = { acc = 0, pow = "0/0", rng = 0, spd = 8, def = 3, hp = 20 },
        })
        Engagement.update()
        open_activation("C")
        State.players.player1.deck = { "CardA", "CardB" }
        State.players.player2.deck = { "CardX", "CardY" }
        table.insert(State.players.player1.hand, "Trial of Stone")
        State.players.player1.echo = 10
        Combat._die_override = nil
        Combat._die_override_persist = false
        local rolls = {}
        -- Records every die and answers 18 inline (no prompt).
        Combat.roll_die = function(pk, cb, ctx)
            table.insert(rolls, { player_key = pk, reason = ctx and ctx.reason })
            return cb(18)
        end
        return rolls
    end

    it(
        "17a. Trial of Stone vs a null-stat defender: ONE die (the ally's), the ally's hit lands, caster draws",
        function()
            local rolls = trial_fixture("S52 Trial Ally", "Murder of Shriekers")
            local lines = capture_prints()
            local hand_before = #State.players.player1.hand - 1 -- the spell leaves the hand

            Spells.play_spell("player1", "Trial of Stone", { "AL", "D" })

            assert.are.equal(1, #rolls, "only the ally rolls -- the defender cannot retaliate")
            assert.are.equal("player1", rolls[1].player_key, "at the ALLY's owner")
            assert.are.equal("trial_of_stone", rolls[1].reason)
            assert.are.equal(1, count_lines(lines, "cannot retaliate (no melee stats)"))
            assert.are.equal(18, State.units.D.health, "the ally's 2-POW hit landed on the defender")
            assert.are.equal(20, State.units.AL.health, "the ally is untouched")
            assert.are.equal(hand_before + 1, #State.players.player1.hand, "the caster draws (ally won 2 > 0)")
        end
    )

    it("17b. Trial of Stone with a null-stat ALLY is refused before any die is rolled", function()
        local rolls = trial_fixture("Murder of Shriekers", "S52 Trial Defender")
        local lines = capture_prints()

        Spells.play_spell("player1", "Trial of Stone", { "AL", "D" })

        assert.are.equal(0, #rolls, "no die rolled")
        assert.are.equal(1, count_lines(lines, "cannot perform a melee attack -- it has no melee stats"))
        assert.are.equal(20, State.units.D.health)
        assert.are.equal(20, State.units.AL.health)
    end)

    it("18. R-S52-6: EITHER null accuracy OR null power bars melee; both present does not", function()
        local fixtures = {
            ["S52 No Acc"] = { name = "S52 No Acc", card_type = "unit", stats = { power_hit = 3, defense = 3 } },
            ["S52 No Pow"] = { name = "S52 No Pow", card_type = "unit", stats = { accuracy = 2, defense = 3 } },
            ["S52 Both"] = { name = "S52 Both", card_type = "unit", stats = { accuracy = 2, power_hit = 3 } },
        }
        for name, card in pairs(fixtures) do
            _G.CARD_DB[name] = card
        end
        unit("NOACC", "player1", { 0, 1, 0 }, { card_name = "S52 No Acc" })
        unit("NOPOW", "player1", { 0, 1, 4 }, { card_name = "S52 No Pow" })
        unit("BOTH", "player1", { 0, 1, 8 }, { card_name = "S52 Both" })
        unit("FOE", "player2", { 0, 1, 2 })

        local got = {
            noacc = Combat.has_melee_stats("NOACC"),
            nopow = Combat.has_melee_stats("NOPOW"),
            both = Combat.has_melee_stats("BOTH"),
            noacc_reason = Combat.validate_melee_attack("NOACC", "FOE").reason,
            nopow_reason = Combat.validate_melee_attack("NOPOW", "FOE").reason,
        }
        for name in pairs(fixtures) do
            _G.CARD_DB[name] = nil
        end

        assert.is_false(got.noacc, "accuracy null -> cannot melee")
        assert.is_false(got.nopow, "power_hit null -> cannot melee")
        assert.is_true(got.both, "both present -> can melee")
        assert.are.equal("unit has no melee stats", got.noacc_reason)
        assert.are.equal("unit has no melee stats", got.nopow_reason)
    end)

    it("16b. F3 control: a plain melee Counterattack defender still retaliates", function()
        counterattack_fixture("S52 Plain Defender", "3/1")
        local log = {}
        spy_retaliation(log)

        Actions.perform_attack("ATK", "DEF", "melee", function() end)

        assert.are.equal(1, #log, "the Counterattack fired")
        assert.are.equal("DEF", log[1].retaliator)
        assert.are.equal("retaliation", log[1].kind)
    end)
end)
