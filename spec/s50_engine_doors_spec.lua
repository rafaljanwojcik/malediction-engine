-- S50 Stage 1b fix round, role ENGINE -- the engine-side doors.
-- Adjudication: s50_stage1b_adjudication.json, verdicts W1, W2 (3), W5 (engine
-- half), W9 (1)(2)(4), W11 / W13 (resolver halves), W15, W16.
--
-- Every example drives the REAL functions with the REAL APSkills.DEFINITIONS /
-- CARD_DB entries; each refused input is chosen so ONLY the gate under test can
-- refuse it, and each accepted one is a shape a seat actually produces.
--
-- THE CONTRACT THESE EXAMPLES PIN:
--
-- W1  -- Spirit Master is a two-target multi-target skill
--        (multi_target { max 2, min 2, distinct }). APSkills.is_valid_target's
--        "spirit_ally_and_enemy" branch: never the caster; an OWN unit is valid
--        iff it is a Spirit (subtype or spirit_type), within 6in of the caster
--        and can melee at least one enemy; an ENEMY is valid iff some valid
--        proxy can melee it. The resolver accepts the pair in either click
--        order and refuses the caster as its own proxy. Usable from both
--        pickers (normal and granted) and offered inside a grant.
-- W2  -- the granted Actions door's skill arm checks composed targets against
--        the skill's own valid targets / count BEFORE the debit.
-- W5  -- Movement.validate_move refuses a NaN destination; the door refuses a
--        non-finite coordinate in x, y or z (Movement.finite_xyz).
-- W9  -- perform_attack refuses an unknown attack_type before undo/AP;
--        execute_granted_attack validates before it consumes the grant;
--        use_fang validates its target before fang_used / the self-damage.
-- W11 -- the Teleport resolver refuses a non-finite destination (refunded).
-- W13 -- the Reforge resolver refuses a target the caster's owner does not own.
-- W15 -- relic_claim: a non-table answer never throws; a claim must match the
--        prompt's own claimable list and be accepted by claim_relic, else ONE
--        amber line and the SAME claimer is re-prompted; past the bound the
--        answer counts as a pass.
-- W16 -- bids must name a card the bidder holds; a zone must be 1..4.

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

-- phases.lua's MAX_UNRECOGNISED_REPROMPTS; Endgame / Bidding mirror it.
local MAX_REPROMPTS = 3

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
    Bidding._die_roll_fn = nil
end

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

local function capture_prints()
    local lines = {}
    _G.printToAll = function(msg, color)
        table.insert(lines, { msg = tostring(msg), color = color })
    end
    return lines
end

local function lines_with(lines, needles)
    local found = {}
    for _, l in ipairs(lines) do
        local all = true
        for _, n in ipairs(needles) do
            if not string.find(l.msg, n, 1, true) then
                all = false
                break
            end
        end
        if all then
            table.insert(found, l)
        end
    end
    return found
end

local function is_amber(color)
    return type(color) == "table" and color.r == 1 and color.g == 0.7 and color.b == 0.4
end

local MELEE_STATS = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 10 }
local FOE_STATS = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 0, hp = 20 }

local function add_unit(id, owner, pos, extra)
    local opts = { unit_id = id, card_name = id, owner = owner, position = pos }
    for k, v in pairs(extra or {}) do
        opts[k] = v
    end
    return State.add_test_unit(opts)
end

local function add_foe(id, pos, stats)
    add_unit(id, "player2", pos, { health = 20, max_health = 20, stats = stats or FOE_STATS })
end

---Open a player1 activation for `unit_id` (must already exist).
local function open_activation(unit_id)
    State.current_phase = "action"
    State.active_player = "player1"
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
    local res = Actions.begin_activation(unit_id)
    assert.is_true(
        res and res.valid or false,
        "fixture: the activation must open (second-cast trap): " .. tostring(res and res.reason)
    )
end

---Run the Actions door once and return the single callback result.
local function run_door(ally, sub, params)
    local calls, result = 0, nil
    Actions.execute_granted_ap_action(ally, sub, params, function(r)
        calls = calls + 1
        result = r
    end)
    assert.are.equal(1, calls, "the door must call back exactly once")
    return result
end

local function assert_untouched(entry, budget)
    assert.are.equal(budget, entry.ap_budget, "AP was debited from the grant")
    assert.is_falsy(entry.consumed, "the grant was consumed")
end

local function ids_of(valid_targets)
    local ids = {}
    for _, t in ipairs(valid_targets) do
        ids[t.unit_id] = true
    end
    return ids
end

-- =========================================================================
-- W1 -- Spirit Master
-- =========================================================================

describe("S50 W1: Spirit Master is a two-target skill usable from a seat", function()
    local lines

    before_each(function()
        reset_all()
        lines = capture_prints()
        Combat._die_override = 20
        Combat._die_override_persist = true
    end)

    ---Griza (the real CARD_DB caster -- herself a Spirit, so the "another" rule
    ---is live), a Spirit ally 2in away, a foe engaged with the Spirit only.
    local function seed(spirit_extra)
        add_unit("s50_griza", "player1", { 0, 1, 0 }, {
            card_name = "Griza, Lingering Wound",
            skills = { { name = "Spirit Master", level = 1 } },
            stats = MELEE_STATS,
        })
        EffectRegistry.register_unit_skills("s50_griza")
        local extra = { stats = MELEE_STATS }
        for k, v in pairs(spirit_extra or {}) do
            extra[k] = v
        end
        add_unit("s50_spirit", "player1", { 2, 1, 0 }, extra)
        State.units["s50_spirit"].spirit_type = true
        add_foe("s50_foe", { 2.5, 1, 0 })
        Engagement.update()
    end

    it("the definition declares the two-target accumulator", function()
        assert.are.same({ max = 2, min = 2, distinct = true }, APSkills.DEFINITIONS["Spirit Master"].multi_target)
    end)

    it("valid targets: the Spirit proxy and the foe -- never the caster (a Spirit herself)", function()
        seed()
        assert.is_true(EffectRegistry.card_has_subtype("Griza, Lingering Wound", "Spirit"), "fixture drift")
        open_activation("s50_griza")
        local ids =
            ids_of(Phases._get_valid_skill_targets("s50_griza", "Spirit Master", APSkills.DEFINITIONS["Spirit Master"]))
        assert.is_nil(ids["s50_griza"], "the caster is offered as its own proxy")
        assert.is_true(ids["s50_spirit"] or false)
        assert.is_true(ids["s50_foe"] or false)
    end)

    it("an own unit that is not a Spirit is not a proxy", function()
        seed()
        add_unit("s50_plain", "player1", { 2, 1, 0.5 }, { stats = MELEE_STATS })
        open_activation("s50_griza")
        assert.is_false(APSkills.is_valid_target("s50_griza", "Spirit Master", "s50_plain"))
    end)

    it("a Spirit ally beyond 6in is not a proxy, and a foe only it can reach is not a target", function()
        seed()
        add_unit("s50_far_spirit", "player1", { 20, 1, 0 }, { stats = MELEE_STATS })
        State.units["s50_far_spirit"].spirit_type = true
        add_foe("s50_far_foe", { 20.5, 1, 0 })
        Engagement.update()
        open_activation("s50_griza")
        assert.is_false(APSkills.is_valid_target("s50_griza", "Spirit Master", "s50_far_spirit"))
        assert.is_false(APSkills.is_valid_target("s50_griza", "Spirit Master", "s50_far_foe"))
    end)

    it("a Spirit ally in range with no enemy in its melee reach is not a proxy", function()
        seed()
        add_unit("s50_idle_spirit", "player1", { -3, 1, 0 }, { stats = MELEE_STATS })
        State.units["s50_idle_spirit"].spirit_type = true
        open_activation("s50_griza")
        assert.is_false(APSkills.is_valid_target("s50_griza", "Spirit Master", "s50_idle_spirit"))
    end)

    local function open_picker()
        Phases._action_skill("s50_griza", "Spirit Master")
        local d = State.pending_decision
        assert.are.equal("action_select_skill_target", d and d.type, "fixture: Spirit Master must open its picker")
        assert.are.equal(2, d.context.max_targets, "the seat accumulator needs max 2 to collect the pair")
        return d
    end

    it("normal picker: proxy then foe (the main.lua accumulator's shape) attacks and spends 1 AP", function()
        seed()
        open_activation("s50_griza")
        open_picker()
        State.resolve_decision({ targets = { "s50_spirit", "s50_foe" } })
        assert.is_true(State.units["s50_foe"].health < 20, "the proxy's attack never landed")
        assert.are.equal(1, State.current_activation.ap)
        assert.are.equal(0, #lines_with(lines, { "failed" }))
    end)

    it("normal picker: foe clicked FIRST is accepted (order-insensitive resolver)", function()
        seed()
        open_activation("s50_griza")
        open_picker()
        State.resolve_decision({ targets = { "s50_foe", "s50_spirit" } })
        assert.is_true(State.units["s50_foe"].health < 20)
        assert.are.equal(1, State.current_activation.ap)
    end)

    it("a wrong-role pair (two allies) is refused by the resolver and refunded", function()
        seed()
        add_unit("s50_spirit2", "player1", { 2, 1, -0.5 }, { stats = MELEE_STATS })
        State.units["s50_spirit2"].spirit_type = true
        Engagement.update()
        open_activation("s50_griza")
        open_picker()
        State.resolve_decision({ targets = { "s50_spirit", "s50_spirit2" } })
        assert.are.equal(2, State.current_activation.ap, "a refused pair burned AP")
        assert.are.equal(20, State.units["s50_foe"].health)
    end)

    it("the resolver refuses the caster as its own proxy", function()
        seed()
        -- A foe IN Griza's own melee reach, so every other resolver check
        -- (ally, Spirit -- Griza is one -- within 6in of herself, a legal
        -- melee) passes and ONLY the "another" term can refuse.
        add_foe("s50_foe_at_griza", { -0.5, 1, 0 })
        Engagement.update()
        open_activation("s50_griza")
        assert.is_true(Combat.validate_melee_attack("s50_griza", "s50_foe_at_griza").valid, "fixture: must be legal")
        local r
        APSkills.use_skill("s50_griza", "Spirit Master", { "s50_griza", "s50_foe_at_griza" }, function(x)
            r = x
        end)
        assert.is_false(r.valid)
        assert.are.equal(2, State.current_activation.ap)
        assert.are.equal(20, State.units["s50_foe_at_griza"].health)
    end)

    it("is offered inside a grant and resolves there (budget 2 -> consumed, foe damaged)", function()
        add_unit("s50_caster", "player1", { 0, 1, 10 })
        seed()
        open_activation("s50_caster")
        local entry = { unit_id = "s50_griza", action = "ap_action", ap_budget = 2 }
        table.insert(State.current_activation.granted_actions, entry)
        local offered = {}
        for _, e in ipairs(APSkills.get_grantable_skills("s50_griza", 2)) do
            offered[e.skill_name] = true
        end
        assert.is_true(offered["Spirit Master"] or false, "Spirit Master is hidden from the grant offer")
        local continues = 0
        Phases._run_granted_ap_action(entry, function()
            continues = continues + 1
        end)
        State.resolve_decision({ action = "skill", skill_name = "Spirit Master" })
        local d = State.pending_decision
        assert.are.equal("action_granted_ap_skill_target", d and d.type)
        assert.are.equal(2, d.context.max_targets)
        State.resolve_decision({ targets = { "s50_spirit", "s50_foe" } })
        assert.is_true(State.units["s50_foe"].health < 20)
        assert.is_true(entry.consumed)
        assert.are.equal(1, entry.ap_budget)
    end)

    it("the Actions door executes a legal composed pair inside a grant", function()
        add_unit("s50_caster", "player1", { 0, 1, 10 })
        seed()
        open_activation("s50_caster")
        local entry = { unit_id = "s50_griza", action = "ap_action", ap_budget = 2 }
        table.insert(State.current_activation.granted_actions, entry)
        local r =
            run_door("s50_griza", "skill", { skill_name = "Spirit Master", targets = { "s50_spirit", "s50_foe" } })
        assert.is_true(r.valid, tostring(r.reason))
        assert.is_true(State.units["s50_foe"].health < 20)
    end)
end)

-- =========================================================================
-- W2 (3) -- the granted door's skill arm checks composed targets
-- =========================================================================

describe("S50 W2: the granted Actions door validates composed skill targets before the debit", function()
    before_each(function()
        reset_all()
        capture_prints()
    end)

    local function seed_heal_grant()
        add_unit("s50_caster", "player1", { 0, 1, 10 })
        add_unit("s50_ally", "player1", { 0, 1, 0 }, { skills = { { name = "Heal", level = 1 } } })
        EffectRegistry.register_unit_skills("s50_ally")
        add_unit("s50_wounded", "player1", { 0, 1, 1.5 }, { max_health = 8 })
        State.units["s50_wounded"].health = 2
        add_foe("s50_far", { 30, 1, 0 })
        State.units["s50_far"].health = 5
        open_activation("s50_caster")
        local entry = { unit_id = "s50_ally", action = "ap_action", ap_budget = 2 }
        table.insert(State.current_activation.granted_actions, entry)
        return entry
    end

    it("Heal on an enemy 30in away is refused, the budget untouched, nobody healed", function()
        local entry = seed_heal_grant()
        local r = run_door("s50_ally", "skill", { skill_name = "Heal", targets = { "s50_far" } })
        assert.is_false(r.valid)
        assert.is_truthy(string.find(r.reason or "", "Heal", 1, true), tostring(r.reason))
        assert_untouched(entry, 2)
        assert.are.equal(5, State.units["s50_far"].health)
    end)

    it("Heal with no targets at all is refused before the debit", function()
        local entry = seed_heal_grant()
        local r = run_door("s50_ally", "skill", { skill_name = "Heal" })
        assert.is_false(r.valid)
        assert_untouched(entry, 2)
    end)

    it("(pin) Heal on a valid ally resolves through the door", function()
        local entry = seed_heal_grant()
        local r = run_door("s50_ally", "skill", { skill_name = "Heal", targets = { "s50_wounded" } })
        assert.is_true(r.valid, tostring(r.reason))
        assert.is_true(entry.consumed)
        assert.is_true(State.units["s50_wounded"].health > 2)
    end)
end)

-- =========================================================================
-- W5 (engine half) -- non-finite destinations
-- =========================================================================

describe("S50 W5: NaN / infinite destinations", function()
    local NAN = 0 / 0

    before_each(function()
        reset_all()
        capture_prints()
    end)

    it("Movement.validate_move refuses a NaN x", function()
        add_unit("s50_m", "player1", { 0, 1, 0 })
        assert.is_false(Movement.validate_move("s50_m", { NAN, 1, 0 }).valid)
    end)

    it("Movement.validate_move refuses a NaN z", function()
        add_unit("s50_m", "player1", { 0, 1, 0 })
        assert.is_false(Movement.validate_move("s50_m", { 0, 1, NAN }).valid)
    end)

    it("Movement.validate_move refuses a NaN y (distance ignores y)", function()
        add_unit("s50_m", "player1", { 0, 1, 0 })
        assert.is_false(Movement.validate_move("s50_m", { 1, NAN, 0 }).valid)
    end)

    it("(pin) Movement.validate_move still accepts a legal move", function()
        add_unit("s50_m", "player1", { 0, 1, 0 })
        local r = Movement.validate_move("s50_m", { 1, 1, 0 })
        assert.is_true(r.valid, tostring(r.reason))
    end)

    it("Movement.finite_xyz: array and keyed shapes, every non-finite coordinate refused", function()
        assert.are.same({ 1, 2, 3 }, { Movement.finite_xyz({ 1, 2, 3 }) })
        assert.are.same({ 1, 2, 3 }, { Movement.finite_xyz({ x = 1, y = 2, z = 3 }) })
        assert.is_nil(Movement.finite_xyz({ NAN, 1, 1 }))
        assert.is_nil(Movement.finite_xyz({ 1, NAN, 1 }))
        assert.is_nil(Movement.finite_xyz({ 1, 1, NAN }))
        assert.is_nil(Movement.finite_xyz({ math.huge, 1, 1 }))
        assert.is_nil(Movement.finite_xyz({ 1, -math.huge, 1 }))
        assert.is_nil(Movement.finite_xyz({ x = 1, y = 1, z = NAN }))
        assert.is_nil(Movement.finite_xyz({}))
        assert.is_nil(Movement.finite_xyz("x"))
        assert.is_nil(Movement.finite_xyz(nil))
    end)

    local function seed_move_grant()
        add_unit("s50_caster", "player1", { 0, 1, 10 })
        add_unit("s50_ally", "player1", { 0, 1, 0 })
        open_activation("s50_caster")
        local entry = { unit_id = "s50_ally", action = "ap_action", ap_budget = 2 }
        table.insert(State.current_activation.granted_actions, entry)
        return entry
    end

    for _, case in ipairs({
        { "x", { 0 / 0, 1, 1 } },
        { "y", { 1, 0 / 0, 1 } },
        { "z", { 1, 1, 0 / 0 } },
        { "x (keyed, +inf)", { x = math.huge, y = 1, z = 1 } },
    }) do
        it("the door refuses a non-finite " .. case[1] .. " before the debit", function()
            local entry = seed_move_grant()
            local r = run_door("s50_ally", "move", { destination = case[2] })
            assert.is_false(r.valid)
            assert.is_truthy(string.find(r.reason or "", "destination", 1, true), tostring(r.reason))
            assert_untouched(entry, 2)
            assert.are.same({ 0, 1, 0 }, State.units["s50_ally"].position)
        end)
    end

    it("(pin) the door still moves on a legal destination", function()
        local entry = seed_move_grant()
        local r = run_door("s50_ally", "move", { destination = { 1, 1, 0 } })
        assert.is_true(r.valid, tostring(r.reason))
        assert.is_true(entry.consumed)
    end)
end)

-- =========================================================================
-- W9 -- attack doors validate before they spend
-- =========================================================================

describe("S50 W9: attack doors validate before they spend", function()
    local lines

    before_each(function()
        reset_all()
        lines = capture_prints()
        Combat._die_override = 20
    end)

    it("perform_attack: an unknown attack_type is refused with AP and undo untouched", function()
        add_unit("s50_u", "player1", { 0, 1, 0 }, { stats = MELEE_STATS })
        add_foe("s50_foe", { 0.5, 1, 0 })
        Engagement.update()
        open_activation("s50_u")
        State.clear_undo()
        local calls, r = 0, nil
        Actions.perform_attack("s50_u", "s50_foe", "bogus", function(x)
            calls = calls + 1
            r = x
        end)
        assert.are.equal(1, calls)
        assert.is_false(r.valid)
        assert.is_truthy(string.find(r.reason or "", "unknown attack type", 1, true), tostring(r.reason))
        assert.are.equal(2, State.current_activation.ap, "the refused attack spent AP")
        assert.is_falsy(State.undo_available, "the refused attack pushed an undo snapshot")
        assert.are.equal(20, State.units["s50_foe"].health)
    end)

    it("perform_attack: a non-scalar attack_type is labelled by its type (no tostring)", function()
        add_unit("s50_u", "player1", { 0, 1, 0 }, { stats = MELEE_STATS })
        add_foe("s50_foe", { 0.5, 1, 0 })
        open_activation("s50_u")
        local r
        Actions.perform_attack("s50_u", "s50_foe", {}, function(x)
            r = x
        end)
        assert.is_false(r.valid)
        assert.is_truthy(string.find(r.reason or "", "<table>", 1, true), tostring(r.reason))
        assert.are.equal(2, State.current_activation.ap)
    end)

    local function seed_granted_attack()
        add_unit("s50_caster", "player1", { 0, 1, 10 })
        add_unit("s50_ally", "player1", { 0, 1, 0 }, { stats = MELEE_STATS })
        add_foe("s50_near", { 0.5, 1, 0 })
        add_foe("s50_far", { 20, 1, 0 })
        Engagement.update()
        open_activation("s50_caster")
        local entry = { unit_id = "s50_ally", action = "attack" }
        table.insert(State.current_activation.granted_actions, entry)
        return entry
    end

    it("execute_granted_attack: an out-of-reach target is refused, the grant NOT consumed", function()
        local entry = seed_granted_attack()
        local r
        Actions.execute_granted_attack("s50_ally", "s50_far", "melee", function(x)
            r = x
        end)
        assert.is_false(r.valid)
        assert.is_falsy(entry.consumed, "the refused attack consumed the grant")
        assert.are.equal(20, State.units["s50_far"].health)
    end)

    it("execute_granted_attack: an unknown attack_type is refused, the grant NOT consumed", function()
        local entry = seed_granted_attack()
        local r
        Actions.execute_granted_attack("s50_ally", "s50_near", "bogus", function(x)
            r = x
        end)
        assert.is_false(r.valid)
        assert.is_truthy(string.find(r.reason or "", "unknown attack type", 1, true), tostring(r.reason))
        assert.is_falsy(entry.consumed)
    end)

    it("(pin) execute_granted_attack on a valid target consumes and damages", function()
        local entry = seed_granted_attack()
        local r
        Actions.execute_granted_attack("s50_ally", "s50_near", "melee", function(x)
            r = x
        end)
        assert.is_true(r.valid, tostring(r.reason))
        assert.is_true(entry.consumed)
        assert.is_true(State.units["s50_near"].health < 20)
    end)

    local function seed_fang()
        add_unit("s50_fang", "player1", { 0, 1, 0 }, {
            health = 10,
            max_health = 10,
            attachments = { "Fang of the Damned" },
            stats = MELEE_STATS,
        })
        add_foe("s50_near", { 0.5, 1, 0 })
        add_foe("s50_far", { 20, 1, 0 })
        Engagement.update()
        open_activation("s50_fang")
    end

    it("use_fang: a target out of reach is refused BEFORE the self-damage and fang_used", function()
        seed_fang()
        local r
        Actions.use_fang("s50_fang", "s50_far", "melee", function(x)
            r = x
        end)
        assert.is_false(r.valid)
        assert.are.equal(10, State.units["s50_fang"].health, "the 3 self-damage applied for a refused target")
        assert.is_falsy(State.current_activation.fang_used, "fang_used was burned on a refused target")
        assert.are.equal(1, #lines_with(lines, { "Fang of the Damned" }), "the refusal must be printed once")
    end)

    it("use_fang: a target naming no unit is refused before the self-damage", function()
        seed_fang()
        local r
        Actions.use_fang("s50_fang", "nope", "melee", function(x)
            r = x
        end)
        assert.is_false(r.valid)
        assert.are.equal(10, State.units["s50_fang"].health)
        assert.is_falsy(State.current_activation.fang_used)
    end)

    it("(pin) use_fang on a valid target still pays and attacks", function()
        seed_fang()
        local r
        Actions.use_fang("s50_fang", "s50_near", "melee", function(x)
            r = x
        end)
        assert.is_true(r.valid, tostring(r.reason))
        assert.is_true(State.current_activation.fang_used)
        assert.is_true(State.units["s50_near"].health < 20)
    end)
end)

-- =========================================================================
-- W11 / W13 -- the Teleport and Reforge resolvers
-- =========================================================================

describe("S50 W11 / W13: the Teleport and Reforge resolvers refuse (refunded)", function()
    before_each(function()
        reset_all()
        capture_prints()
    end)

    for _, case in ipairs({
        { "an empty table", {} },
        { "a NaN x", { 0 / 0, 1, 0 } },
        { "a NaN y", { 1, 0 / 0, 0 } },
        { "an infinite z", { 1, 1, math.huge } },
    }) do
        it("Teleport refuses " .. case[1] .. " and refunds the 2 AP", function()
            add_unit("s50_tp", "player1", { 0, 1, 0 }, { skills = { { name = "Teleport", level = 1 } } })
            EffectRegistry.register_unit_skills("s50_tp")
            open_activation("s50_tp")
            local r
            local ok = pcall(APSkills.use_skill, "s50_tp", "Teleport", { case[2] }, function(x)
                r = x
            end)
            assert.is_true(ok, "the resolver threw")
            assert.is_false(r.valid)
            assert.are.equal(2, State.current_activation.ap)
            assert.are.same({ 0, 1, 0 }, State.units["s50_tp"].position)
        end)
    end

    it("(pin) Teleport to a finite destination moves and spends 2", function()
        add_unit("s50_tp", "player1", { 0, 1, 0 }, { skills = { { name = "Teleport", level = 1 } } })
        EffectRegistry.register_unit_skills("s50_tp")
        open_activation("s50_tp")
        local r
        APSkills.use_skill("s50_tp", "Teleport", { { 5, 1, 5 } }, function(x)
            r = x
        end)
        assert.is_true(r.valid, tostring(r.reason))
        assert.are.equal(0, State.current_activation.ap)
    end)

    local ITEM = "Amulet of Vigor"

    local function seed_reforge()
        assert.are.equal("attachment", CARD_DB[ITEM].card_type, "fixture drift")
        add_unit("s50_rf", "player1", { 0, 1, 0 }, { skills = { { name = "Reforge", level = 1 } } })
        EffectRegistry.register_unit_skills("s50_rf")
        add_unit("s50_enemy", "player2", { 3, 1, 0 })
        add_unit("s50_friend", "player1", { -3, 1, 0 })
        State.players.player1.discard = { ITEM }
        open_activation("s50_rf")
    end

    it("Reforge refuses an ENEMY target: no attachment, item still in discard, AP refunded", function()
        seed_reforge()
        local r
        APSkills.use_skill("s50_rf", "Reforge", { ITEM, "s50_enemy" }, function(x)
            r = x
        end)
        assert.is_false(r.valid)
        assert.are.same({}, State.units["s50_enemy"].attachments)
        assert.are.same({ ITEM }, State.players.player1.discard)
        assert.are.equal(2, State.current_activation.ap)
    end)

    it("(pin) Reforge onto an own ally equips", function()
        seed_reforge()
        local r
        APSkills.use_skill("s50_rf", "Reforge", { ITEM, "s50_friend" }, function(x)
            r = x
        end)
        assert.is_true(r.valid, tostring(r.reason))
        assert.are.same({}, State.players.player1.discard)
    end)
end)

-- =========================================================================
-- W15 -- relic_claim answers
-- =========================================================================

describe("S50 W15: relic_claim answers are checked against the prompt", function()
    local lines
    local done

    local function relic_name()
        local names = {}
        for name, data in pairs(CARD_DB) do
            if data.card_type == "relic" then
                table.insert(names, name)
            end
        end
        table.sort(names)
        return names[1]
    end

    before_each(function()
        reset_all()
        lines = capture_prints()
        done = 0
        State.current_phase = "end_phase"
        State.add_test_unit({ unit_id = "s50_p1u", owner = "player1", position = { 0, 1, 0 } })
        State.add_test_unit({ unit_id = "s50_p2u", owner = "player2", position = { 20, 1, 20 } })
        State.add_test_husk({ husk_id = "s50_h1", position = { 0, 1, 0 } })
        State.add_test_husk({ husk_id = "s50_h2", position = { 20, 1, 20 } })
        State.relic_display = { relic_name() }
        State.relic_deck = {}
    end)

    local function start()
        Endgame._claiming_round("player1", "player2", false, false, function()
            done = done + 1
        end)
        local d = State.pending_decision
        assert.are.equal("relic_claim", d and d.type)
        assert.are.equal("player1", d.player_key)
        return d
    end

    local function assert_reprompted_p1()
        local d = State.pending_decision
        assert.are.equal("relic_claim", d and d.type, "the claimer was not re-prompted")
        assert.are.equal("player1", d.player_key, "the turn passed on a refused answer")
        assert.are.equal(0, #State.units["s50_p1u"].attachments)
    end

    it("a number answer does not throw and re-prompts the same claimer", function()
        -- S193 (online fix 5.2): debug output; the [decision] trace is gated behind Config.DEBUG_BEACONS
        local prev_beacons = Config.DEBUG_BEACONS
        Config.DEBUG_BEACONS = true
        finally(function()
            Config.DEBUG_BEACONS = prev_beacons
        end)
        start()
        State.resolve_decision(1)
        assert.is_nil(State._last_decision_drain_error)
        assert_reprompted_p1()
        local hits = lines_with(lines, { "relic_claim" })
        assert.are.equal(1, #hits)
        assert.is_true(is_amber(hits[1].color))
    end)

    it("an empty table is not booked as a claim", function()
        start()
        State.resolve_decision({})
        assert_reprompted_p1()
        assert.is_truthy(State.husks["s50_h1"], "the husk was consumed by an empty answer")
    end)

    it("a claim naming the OPPONENT's eligible unit is refused", function()
        start()
        State.resolve_decision({
            unit_id = "s50_p2u",
            husk_id = "s50_h2",
            source = { type = "display", relic_name = State.relic_display[1] },
        })
        assert_reprompted_p1()
        assert.are.equal(0, #State.units["s50_p2u"].attachments)
    end)

    it("a claim claim_relic refuses (deck empty) re-prompts instead of passing the turn", function()
        start()
        State.resolve_decision({ unit_id = "s50_p1u", husk_id = "s50_h1", source = { type = "deck" } })
        assert_reprompted_p1()
    end)

    it("a deterministic bad answer terminates: past the bound (S121) the engine makes the mandatory claim", function()
        local asked = 0
        State._decision_auto_resolver = function(d)
            if d.type == "relic_claim" and d.player_key == "player1" then
                asked = asked + 1
                return 1
            end
            return { pass = true }
        end
        Endgame._claiming_round("player1", "player2", false, false, function()
            done = done + 1
        end)
        assert.are.equal(MAX_REPROMPTS + 1, asked)
        assert.are.equal(1, done, "the claim round never finished")
    end)

    it("(pin) a seat claim from claimable resolves and passes the turn", function()
        local d = start()
        local c = d.context.claimable[1]
        State.resolve_decision({
            unit_id = c.unit_id,
            husk_id = c.husk_id,
            source = { type = "display", relic_name = d.context.available_relics[1] },
        })
        assert.are.equal(1, #State.units["s50_p1u"].attachments)
        local after = State.pending_decision
        assert.is_true(after == nil or after.player_key ~= "player1" or after.type ~= "relic_claim")
    end)

    it("(pin) S121: {pass = true} and nil are REFUSED -- the claim is mandatory", function()
        -- S121: July 2026 RB p16 "A unit must claim a relic if all four of these
        -- conditions are true"; FAQ p14 RELICS "Can a unit intentionally not
        -- claim a relic even though it is able to? A: No."
        start()
        State.resolve_decision({ pass = true })
        assert_reprompted_p1()
        State.resolve_decision(nil)
        assert_reprompted_p1()
    end)
end)

-- =========================================================================
-- W16 -- bids and the deployment-zone answer
-- =========================================================================

describe("S50 W16: bids must name a held card; zones must be 1..4", function()
    local lines
    local CHEAP = "Amulet of Vigor"
    local DEAR = "Andravon"

    before_each(function()
        reset_all()
        lines = capture_prints()
    end)

    it("an initiative challenger bidding a card it does not hold changes nothing", function()
        State.initiative = "player1"
        State.players.player1.hand = { CHEAP }
        State.players.player2.hand = { CHEAP }
        local done = 0
        Bidding.start_initiative_bid(function()
            done = done + 1
        end)
        assert.are.equal("initiative_bid_challenger", State.pending_decision and State.pending_decision.type)
        State.resolve_decision(DEAR)
        assert.are.equal(
            "initiative_bid_challenger",
            State.pending_decision and State.pending_decision.type,
            "an unheld bid advanced to the holder"
        )
        assert.are.equal("player1", State.initiative)
        assert.are.same({ CHEAP }, State.players.player1.hand, "the holder's card was banished")
        local hits = lines_with(lines, { "initiative_bid_challenger" })
        assert.are.equal(1, #hits)
        assert.is_true(is_amber(hits[1].color))
        assert.are.equal(0, done)
    end)

    it("a deterministic unheld challenger terminates as a pass", function()
        State.initiative = "player1"
        State.players.player1.hand = { CHEAP }
        State.players.player2.hand = { CHEAP }
        local asked = 0
        State._decision_auto_resolver = function(d)
            if d.type == "initiative_bid_challenger" then
                asked = asked + 1
                return DEAR
            end
        end
        local done = 0
        Bidding.start_initiative_bid(function()
            done = done + 1
        end)
        assert.are.equal(MAX_REPROMPTS + 1, asked)
        assert.are.equal(1, done)
        assert.are.equal("player1", State.initiative)
    end)

    it("a holder answering an unheld card is re-prompted, and past the bound forfeits", function()
        State.initiative = "player1"
        State.players.player1.hand = { CHEAP }
        State.players.player2.hand = { DEAR }
        local asked = 0
        State._decision_auto_resolver = function(d)
            if d.type == "initiative_bid_challenger" then
                return DEAR
            elseif d.type == "initiative_bid_holder" then
                asked = asked + 1
                return "Nope"
            end
        end
        Bidding.start_initiative_bid(function() end)
        assert.are.equal(MAX_REPROMPTS + 1, asked)
        assert.are.equal("player2", State.initiative, "the bound must resolve as the holder's forfeit")
        assert.are.same({ CHEAP }, State.players.player1.hand)
    end)

    it("(pin) a held challenger bid reaches the holder", function()
        State.initiative = "player1"
        State.players.player1.hand = { CHEAP }
        State.players.player2.hand = { DEAR }
        Bidding.start_initiative_bid(function() end)
        State.resolve_decision(DEAR)
        assert.are.equal("initiative_bid_holder", State.pending_decision and State.pending_decision.type)
    end)

    it("a setup bid naming an unheld card re-prompts the SAME bidder", function()
        State.players.player1.hand = { CHEAP }
        State.players.player2.hand = { DEAR }
        Bidding.start_setup_bid(function() end)
        State.resolve_decision(DEAR)
        local d = State.pending_decision
        assert.are.equal("setup_bid", d and d.type)
        assert.are.equal("player1", d.player_key, "player1's unheld bid advanced to player2")
        assert.are.equal(1, #lines_with(lines, { "setup_bid" }))
    end)

    it("player2's setup bid naming an unheld card re-prompts player2 (player1's bid kept)", function()
        State.players.player1.hand = { CHEAP }
        State.players.player2.hand = { DEAR }
        Bidding.start_setup_bid(function() end)
        State.resolve_decision(CHEAP)
        assert.are.equal("player2", State.pending_decision and State.pending_decision.player_key)
        State.resolve_decision(CHEAP)
        local d = State.pending_decision
        assert.are.equal("setup_bid", d and d.type, "player2's unheld bid was revealed and resolved")
        assert.are.equal("player2", d.player_key)
        assert.are.same({ CHEAP }, State.players.player1.hand, "player1's card was banished")
        assert.are.same({ DEAR }, State.players.player2.hand)
        -- and the re-prompted bidder can still bid for real
        State.resolve_decision(DEAR)
        assert.are.equal("setup_bid_choice", State.pending_decision and State.pending_decision.type)
        assert.are.equal("player2", State.pending_decision.player_key)
    end)

    it("a setup bid that is not a string does not throw and re-prompts", function()
        State.players.player1.hand = { CHEAP }
        State.players.player2.hand = { DEAR }
        Bidding.start_setup_bid(function() end)
        State.resolve_decision({ 1 })
        local d = State.pending_decision
        assert.are.equal("setup_bid", d and d.type)
        assert.are.equal("player1", d.player_key)
    end)

    local function to_zone_choice(choice)
        State.players.player1.hand = { DEAR }
        State.players.player2.hand = { CHEAP }
        Bidding.start_setup_bid(function() end)
        State.resolve_decision(DEAR)
        State.resolve_decision(CHEAP)
        -- The reveal pause may defer; drive any Wait the mock queued.
        if _tts_mock and _tts_mock.flush_waits then
            _tts_mock.flush_waits()
        end
        assert.are.equal("setup_bid_choice", State.pending_decision and State.pending_decision.type)
        State.resolve_decision(choice)
        assert.are.equal("deployment_zone_choice", State.pending_decision and State.pending_decision.type)
    end

    it("a deployment zone outside 1..4 is refused and re-prompted", function()
        to_zone_choice("deployment_zone")
        State.resolve_decision(7)
        assert.are.equal("deployment_zone_choice", State.pending_decision and State.pending_decision.type)
        assert.is_true(type(State.deployment_zone) ~= "table" or State.deployment_zone.player1 == nil)
    end)

    it("(pin) a corner 1..4 is stored with its opposite", function()
        to_zone_choice("deployment_zone")
        State.resolve_decision(2)
        assert.are.equal(2, State.deployment_zone.player1)
        assert.are.equal(3, State.deployment_zone.player2)
    end)
end)
