-- S151 (stage-2 session S-A, docs/dev/agent_bridge.md task 8): a CHARGE or a
-- SHIFT as the granted action.
--
-- Owner rulings 2026-11-20 (docs/reference/game_rules.md 6.7, decisions 6 and
-- 8 in docs/dev/agent_bridge.md): a charge (6.4) or a shift (6.5) counts as "an
-- action that costs up to 2 AP" for exactly three grants:
--   * Unstoppable Rush: "An ally performs an action or uses an ability that
--     costs up to 2AP." -- ONE action; the charge / shift consumes the grant.
--   * Last Wail: "Whenever a Spirit ally you own is defeated, before removing it
--     from the battlefield, you may have it perform an action that costs up to
--     2 AP." -- ONE action.
--   * Entrap the Mind: "... use up to 2AP to perform actions or use its
--     abilities as if it were its own activation ..." -- a BALANCE, so a 2-AP
--     charge / shift fits only while 2 AP are left (its first action).
-- Grants worded attack or move only, and the 1-AP grants, are not widened. A
-- Single Minded unit never charges or shifts (FAQ, SINGLE MINDED).
--
-- Every unit is its REAL CARD_DB row.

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
require("flow")
require("main")
require("bot")

local PRISTINE_EVENTS = Events.snapshot()

local MASHR = "Mashr" -- basic Human, Convoke Fallen; acc 1 pow 2/1 spd 6 def 10 hp 6
local KINSHIP = "Disgraced Kinship" -- basic Fallen, Onslaught; acc 2 pow 3/1 spd 6 def 11 hp 10
local GREED = "Tragedy of Greed" -- basic Spirit, Jinx; acc 2 pow 4/2 spd 6 def 11 hp 8
local UNCAGED = "Uncaged Experiment" -- basic Beast, Nimble + Single Minded; spd 5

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
    Bridge._pending_spell_drop = nil
    Phases._move_continuation = nil
    Phases._action_mode = nil
    Phases._reactive_chargers = {}
    Phases.reset_reprompt_bounds()
    Actions._saved_activation = nil
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    Combat._die_override = 15
    Combat._die_override_persist = true
end

local saved_print
local lines

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    saved_print = _G.printToAll
    lines = {}
    _G.printToAll = function(msg)
        table.insert(lines, tostring(msg))
    end
end)

after_each(function()
    _G.printToAll = saved_print
    Combat._die_override = nil
    Combat._die_override_persist = false
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.pending_decision = nil
    Phases._reactive_chargers = {}
    Phases._action_mode = nil
    _tts_mock.restore()
end)

---A unit built from its REAL CARD_DB row: stats and printed skills.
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
        health = health,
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
    local res = Actions.begin_activation(uid)
    assert.is_true(res and res.valid or false, "fixture: the activation must open: " .. tostring(res and res.reason))
end

local function cast(pk, card_name, targets)
    table.insert(State.players[pk].hand, card_name)
    State.players[pk].echo = 20
    Spells.play_spell(pk, card_name, targets)
end

local function grant_of(uid)
    for _, ga in ipairs(State.current_activation.granted_actions) do
        if ga.unit_id == uid then
            return ga
        end
    end
end

local function door(uid, sub, params)
    local out
    Actions.execute_granted_ap_action(uid, sub, params, function(r)
        out = r
    end)
    return out
end

local function pending()
    return State.pending_decision
end

local function rim(a, b)
    local pa, pb = State.units[a].position, State.units[b].position
    local dx = (pa[1] or pa.x) - (pb[1] or pb.x)
    local dz = (pa[3] or pa.z) - (pb[3] or pb.z)
    return math.sqrt(dx * dx + dz * dz) - Movement.base_radius_of(a) - Movement.base_radius_of(b)
end

local function line_with(needle)
    for _, l in ipairs(lines) do
        if l:find(needle, 1, true) then
            return l
        end
    end
    return nil
end

local function listed_target(ctx, tid)
    for _, ct in ipairs(ctx.charge_targets or {}) do
        if ct.target_id == tid then
            return ct
        end
    end
    return nil
end

-- =========================================================================
-- The Unstoppable Rush board. Red's Mashr "rc" is the active unit, far away.
-- Red's Disgraced Kinship "ka" (the ally) at the origin is ENGAGED with Blue's
-- Mashr "e1" (rim 0.1"). Blue's Mashr "t1" stands 8" up the z axis: rim 6.5",
-- out of melee reach and inside 2xSPD (12") + reach, line of sight clear.
-- =========================================================================
local function rush_board(opts)
    opts = opts or {}
    card_unit("rc", "player1", { -10, 1, -10 }, MASHR)
    card_unit("ka", "player1", { 0, 1, 0 }, opts.ally or KINSHIP)
    card_unit("e1", "player2", { -1.6, 1, 0 }, MASHR)
    if not opts.no_target then
        card_unit("t1", "player2", { 0, 1, 8 }, MASHR)
    end
    activate("rc")
    cast("player1", opts.card or "Unstoppable Rush", { "ka" })
    return grant_of("ka")
end

local function run_grant(entry)
    local done = { n = 0 }
    Phases._run_granted_ap_action(entry, function()
        done.n = done.n + 1
    end)
    return done
end

describe("S151 -- the grant flags are set by each grant's own text", function()
    it("F1. Unstoppable Rush's entry carries allow_charge and allow_shift", function()
        local entry = rush_board()
        assert.are.equal("ap_action", entry.action)
        assert.are.equal(2, entry.ap_budget)
        assert.is_true(entry.allow_charge == true)
        assert.is_true(entry.allow_shift == true)
    end)

    it("F2. Adrenaline Rush (1 AP), Valorous Command (attack) and Liastrum Stride (move) carry neither", function()
        for _, card in ipairs({ "Adrenaline Rush", "Valorous Command", "Liastrum Stride" }) do
            reset_all()
            local entry = rush_board({ card = card })
            assert.is_table(entry, card .. ": a grant was made")
            assert.is_nil(entry.allow_charge, card)
            assert.is_nil(entry.allow_shift, card)
        end
    end)
end)

describe("S151 -- the offer (action_granted_ap_choose's context)", function()
    it("O1. Unstoppable Rush offers the charge target (with its landing) and the shift", function()
        local entry = rush_board()
        run_grant(entry)
        local d = pending()
        assert.are.equal("action_granted_ap_choose", d.type)
        local ct = listed_target(d.context, "t1")
        assert.is_table(ct, "t1 is a charge target")
        assert.is_table(ct.dest)
        assert.is_nil(listed_target(d.context, "e1"), "an engaged enemy is never a charge target (6.4 step 2)")
        assert.is_true(d.context.can_shift == true)
    end)

    it("O2. Adrenaline Rush (budget 1) offers neither", function()
        local entry = rush_board({ card = "Adrenaline Rush" })
        run_grant(entry)
        local d = pending()
        assert.are.equal("action_granted_ap_choose", d.type)
        assert.are.equal(0, #(d.context.charge_targets or {}))
        assert.is_falsy(d.context.can_shift)
    end)

    it("O3. a Single Minded ally offered neither, and the door refuses both before the debit", function()
        local entry = rush_board({ ally = UNCAGED })
        run_grant(entry)
        local d = pending()
        assert.are.equal(0, #(d.context.charge_targets or {}), "no charge for a Single Minded unit")
        assert.is_falsy(d.context.can_shift, "no shift for a Single Minded unit")
        local r1 = door("ka", "charge", { target_id = "t1" })
        assert.is_false(r1.valid)
        local r2 = door("ka", "shift", { destination = { 3, 1, 0 } })
        assert.is_false(r2.valid)
        assert.are.equal(2, entry.ap_budget, "nothing debited")
        assert.is_falsy(entry.consumed)
    end)

    it("O4. no valid charge target: no charge, the shift still offered", function()
        local entry = rush_board({ no_target = true })
        run_grant(entry)
        local d = pending()
        assert.are.equal(0, #(d.context.charge_targets or {}))
        assert.is_true(d.context.can_shift == true)
    end)
end)

describe("S151 -- the Unstoppable Rush charge", function()
    it("C1. the free hit first, then the move to a legal landing and the granted action attack; one action", function()
        local entry = rush_board()
        local resolved = {}
        Events.on("on_attack_resolved", function(ev)
            table.insert(resolved, { attacker = ev.attacker_id, target = ev.target_id, granted = ev.granted })
        end, { source_id = "spec:s151" })
        local charging_at_roll = nil
        Events.on("on_attack_result", function(ev)
            if ev.attacker_id == "ka" then
                charging_at_roll = Phases.is_charging("ka")
            end
        end, { source_id = "spec:s151" })
        local done = run_grant(entry)
        local ap_before = State.current_activation.ap
        State.resolve_decision({ action = "charge", target_id = "t1" })
        -- the free hit: e1 (acc 1 + 15 = 16 >= def 11) hits ka for 2.
        assert.are.equal(8, State.units.ka.health, "the engaged enemy's free hit came first")
        assert.is_true(rim("ka", "t1") <= 1 + 1e-6, "landed in melee reach: " .. tostring(rim("ka", "t1")))
        -- ka (acc 2 + 15 = 17 >= def 10) hits t1 for 3.
        assert.are.equal(3, State.units.t1.health)
        assert.is_true(entry.consumed == true, "the charge consumed the grant")
        assert.are.equal(ap_before, State.current_activation.ap, "the active unit's AP is untouched")
        assert.are.equal(1, done.n, "the grant flow ended once")
        local granted_attack = nil
        for _, r in ipairs(resolved) do
            if r.attacker == "ka" then
                granted_attack = r
            end
        end
        assert.is_table(granted_attack, "the charge's attack fired on_attack_resolved")
        assert.is_true(granted_attack.granted == true, "as the granted action attack")
        assert.are.equal("t1", granted_attack.target)
        assert.is_true(charging_at_roll == true, "Phases.is_charging reads the granted charger (Brutal Charge)")
        assert.is_false(Phases.is_charging("ka"), "the mark is cleared after")
        assert.is_truthy(line_with("granted charge"), "labelled (granted charge)")
        assert.is_falsy(State.current_activation.is_charging, "the active unit's flags are not touched")
        assert.is_falsy(State.current_activation.charged_this_activation)
    end)

    it("C2. a charge answer is never resolved as an attack (the branch comes before target_id)", function()
        local entry = rush_board()
        run_grant(entry)
        State.resolve_decision({ action = "charge", target_id = "t1", attack_type = "melee" })
        assert.is_true(entry.consumed == true)
        assert.is_true(rim("ka", "t1") <= 1 + 1e-6, "it moved: a charge, not an attack answer")
        assert.is_nil(line_with("not a valid target"))
    end)

    it("C3. a target not in charge_targets is refused (bounded) and the grant stays usable", function()
        local entry = rush_board()
        run_grant(entry)
        State.resolve_decision({ action = "charge", target_id = "e1" })
        local d = pending()
        assert.are.equal("action_granted_ap_choose", d and d.type, "re-raised")
        assert.are.equal(2, entry.ap_budget)
        assert.is_falsy(entry.consumed)
        assert.is_truthy(line_with("charge"))
        -- still usable
        State.resolve_decision({ action = "charge", target_id = "t1" })
        assert.is_true(entry.consumed == true)
    end)

    it("C4. a malformed charge destination is refused; the grant stays usable", function()
        local entry = rush_board()
        run_grant(entry)
        State.resolve_decision({ action = "charge", target_id = "t1", destination = { 0 / 0, 1, 3 } })
        assert.are.equal("action_granted_ap_choose", pending() and pending().type)
        assert.are.equal(2, entry.ap_budget)
        assert.is_falsy(entry.consumed)
        assert.are.equal(0, State.units.ka.position[1])
    end)

    it("C5. a landing the door refuses (out of melee reach) is refunded; the ally does not move", function()
        local entry = rush_board()
        run_grant(entry)
        State.resolve_decision({ action = "charge", target_id = "t1", destination = { 0, 1, 3 } })
        assert.are.equal("action_granted_ap_choose", pending() and pending().type)
        assert.are.equal(2, entry.ap_budget, "refunded")
        assert.is_falsy(entry.consumed)
        assert.are.equal(0, State.units.ka.position[3])
        assert.are.equal(10, State.units.ka.health, "no free hit was rolled for a refused charge")
    end)

    it("C6. a human's drop beside the target charges it (the target from the drop)", function()
        local entry = rush_board()
        run_grant(entry)
        State.resolve_decision({ action = "charge", destination = { 0, 1, 6.4 } })
        assert.is_true(entry.consumed == true)
        assert.is_true(rim("ka", "t1") <= 1 + 1e-6)
        assert.are.equal(3, State.units.t1.health)
    end)

    it("C7. a drop beside no chargeable enemy is refused and re-raised, nothing spent", function()
        local entry = rush_board()
        run_grant(entry)
        State.resolve_decision({ action = "charge", destination = { 4, 1, 3 } })
        assert.are.equal("action_granted_ap_choose", pending() and pending().type)
        assert.are.equal(2, entry.ap_budget)
        assert.are.equal(10, State.units.ka.health)
    end)

    it("C8. a drop in reach of two chargeable enemies raises action_granted_charge_pick", function()
        rush_board()
        card_unit("t2", "player2", { 1.7, 1, 8 }, MASHR)
        local entry = grant_of("ka")
        run_grant(entry)
        assert.is_table(listed_target(pending().context, "t2"), "fixture: t2 is chargeable too")
        State.resolve_decision({ action = "charge", destination = { 0.85, 1, 6.4 } })
        local d = pending()
        assert.are.equal("action_granted_charge_pick", d and d.type)
        assert.are.same({ "t1", "t2" }, d.context.candidates)
        State.resolve_decision({ target_id = "t2" })
        assert.is_true(entry.consumed == true)
        assert.are.equal(3, State.units.t2.health)
        assert.are.equal(6, State.units.t1.health)
    end)
end)

describe("S151 -- the Unstoppable Rush shift", function()
    it("S1. an engaged ally shifts out: no free hit, the grant consumed, the active AP unchanged", function()
        local entry = rush_board()
        local moved = nil
        Events.on("on_move_resolved", function(p)
            if p.unit_id == "ka" then
                moved = p
            end
        end, { source_id = "spec:s151" })
        local done = run_grant(entry)
        local ap_before = State.current_activation.ap
        State.resolve_decision({ action = "shift", destination = { 3, 1, 0 } })
        assert.are.equal(3, State.units.ka.position[1])
        assert.are.equal(10, State.units.ka.health, "a shift provokes no free hit (6.5) -- a move would have")
        assert.is_true(entry.consumed == true)
        assert.are.equal(ap_before, State.current_activation.ap)
        assert.are.equal(1, done.n)
        assert.is_table(moved)
        assert.is_true(moved.shift == true)
        assert.are.equal("line", moved.traversal)
        assert.is_truthy(line_with("granted shift"))
    end)

    it("S2. past SPD: refused, refunded, still usable", function()
        local entry = rush_board()
        run_grant(entry)
        State.resolve_decision({ action = "shift", destination = { 14, 1, 0 } })
        assert.are.equal("action_granted_ap_choose", pending() and pending().type)
        assert.are.equal(2, entry.ap_budget)
        assert.is_falsy(entry.consumed)
        assert.are.equal(0, State.units.ka.position[1])
        State.resolve_decision({ action = "shift", destination = { 3, 1, 0 } })
        assert.is_true(entry.consumed == true)
    end)

    it("S3. onto a base: refused, refunded", function()
        local entry = rush_board()
        run_grant(entry)
        State.resolve_decision({ action = "shift", destination = { 0, 1, 8 } })
        assert.are.equal("action_granted_ap_choose", pending() and pending().type)
        assert.are.equal(2, entry.ap_budget)
        assert.are.equal(0, State.units.ka.position[3])
    end)

    it("S4. through an obstacle: refused, refunded", function()
        local poly = { { 1.3, -0.3 }, { 1.7, -0.3 }, { 1.7, 0.3 }, { 1.3, 0.3 } }
        Terrain.register_terrain({
            guid = "short_region",
            card_name = "Low Rock",
            position = { 1.5, 0, 0 },
            footprint = Geometry.make_footprint({ poly }, { 1.5, 0 }, 0),
            regions = { { kind = "short", polygon = poly } },
            skills = {},
        })
        local entry = rush_board()
        run_grant(entry)
        State.resolve_decision({ action = "shift", destination = { 3.5, 1, 0 } })
        assert.are.equal("action_granted_ap_choose", pending() and pending().type)
        assert.are.equal(2, entry.ap_budget)
        assert.are.equal(0, State.units.ka.position[1])
        assert.is_truthy(line_with("obstacle on shift line"))
    end)

    it("S5. a malformed shift destination is refused (bounded) and nothing is spent", function()
        local entry = rush_board()
        run_grant(entry)
        State.resolve_decision({ action = "shift", destination = "here" })
        assert.are.equal("action_granted_ap_choose", pending() and pending().type)
        assert.are.equal(2, entry.ap_budget)
    end)
end)

describe("S151 -- the doors refuse what a grant's text does not allow", function()
    it("D1. Adrenaline Rush: a scripted charge / shift is refused before the debit", function()
        local entry = rush_board({ card = "Adrenaline Rush" })
        assert.is_false(door("ka", "charge", { target_id = "t1" }).valid)
        assert.is_false(door("ka", "shift", { destination = { 3, 1, 0 } }).valid)
        assert.are.equal(1, entry.ap_budget)
        assert.is_falsy(entry.consumed)
    end)

    it("D2. Valorous Command / Liastrum Stride: no AP grant to charge or shift with", function()
        for _, card in ipairs({ "Valorous Command", "Liastrum Stride" }) do
            reset_all()
            local entry = rush_board({ card = card })
            assert.is_false(door("ka", "charge", { target_id = "t1" }).valid, card)
            assert.is_false(door("ka", "shift", { destination = { 3, 1, 0 } }).valid, card)
            assert.is_falsy(entry.consumed, card)
            assert.is_falsy(entry.closed, card)
        end
    end)

    it("D3. Arcane Mirroring's 2-AP lent-skill entry: the flags, not the budget, refuse", function()
        card_unit("rc", "player1", { -10, 1, -10 }, MASHR)
        card_unit("ka", "player1", { 0, 1, 0 }, KINSHIP)
        card_unit("t1", "player2", { 0, 1, 8 }, MASHR)
        activate("rc")
        -- The swift's own entry shape (spells_swift.lua, kind == "skill").
        local entry = {
            unit_id = "ka",
            action = "ap_action",
            ap_budget = 2,
            skipped = true,
            mirror = "arcane_mirroring",
            label = "ARCANE MIRRORING",
            lent_skill = { name = "Onslaught", level = 1 },
        }
        table.insert(State.current_activation.granted_actions, entry)
        local r1 = door("ka", "charge", { target_id = "t1" })
        assert.is_false(r1.valid)
        local r2 = door("ka", "shift", { destination = { 3, 1, 0 } })
        assert.is_false(r2.valid)
        assert.are.equal(2, entry.ap_budget)
        assert.are.equal(0, State.units.ka.position[1])
    end)
end)

-- =========================================================================
-- Last Wail: Blue's Mashr "wa" (active) hits Red's Tragedy of Greed "sp"
-- (2 HP) beside it; Red holds Last Wail. Blue's Mashr "t2" stands 8" up the
-- spirit's own z line.
-- =========================================================================
local function wail_board()
    Legacies.register("player1", "Last Wail")
    card_unit("wa", "player2", { 0, 1, 0 }, MASHR)
    card_unit("sp", "player1", { 1.6, 1, 0 }, GREED, 2)
    card_unit("t2", "player2", { 1.6, 1, 8 }, MASHR)
    activate("wa")
end

describe("S151 -- Last Wail", function()
    it("W1. the dying spirit is offered the charge and the shift", function()
        wail_board()
        local seen = nil
        State._decision_auto_resolver = function(d)
            if d.type == "last_wail" then
                return { last_wail = true }
            end
            if d.type == "action_granted_ap_choose" then
                seen = seen or { targets = d.context.charge_targets, can_shift = d.context.can_shift }
                return "end_granted"
            end
            return nil
        end
        Actions.perform_attack("wa", "sp", "melee", function() end)
        assert.is_table(seen, "the spirit's granted prompt was raised")
        local found = false
        for _, ct in ipairs(seen.targets or {}) do
            found = found or ct.target_id == "t2"
        end
        assert.is_true(found, "t2 is a charge target")
        assert.is_true(seen.can_shift == true)
        assert.is_nil(State.units.sp, "the spirit is removed after its action")
    end)

    -- S289 (December 2026 FAQ p26, IHRENIV follow-up; owner: the action continues): was "the free hit ends the
    -- action, the charge attack never runs". The free hit does not defeat the spirit again; it finishes its charge.
    it("W2. a free hit at the spirit mid-charge does not defeat it again: the charge and its attack go on", function()
        wail_board()
        local wails, defeats, grant_prompts = 0, 0, 0
        Events.on("on_unit_defeated", function(p)
            if p.unit_id == "sp" then
                defeats = defeats + 1
            end
        end, { source_id = "spec:s151" })
        local mastery_before = State.players.player2.mastery or 0
        State._decision_auto_resolver = function(d)
            if d.type == "last_wail" then
                wails = wails + 1
                return { last_wail = true }
            end
            if d.type == "action_granted_ap_choose" then
                grant_prompts = grant_prompts + 1
                if grant_prompts == 1 then
                    return { action = "charge", target_id = "t2" }
                end
                return "end_granted"
            end
            return nil
        end
        local calls = 0
        Actions.perform_attack("wa", "sp", "melee", function()
            calls = calls + 1
        end)
        assert.are.equal(1, wails, "Last Wail asked once")
        assert.are.equal(1, grant_prompts, "one action")
        assert.are.equal(1, defeats, "defeated once")
        assert.is_nil(State.units.sp)
        assert.are.equal(6 - 4, State.units.t2.health, "the charge attack ran (POW 4)")
        assert.is_false(Legacies._last_wail_active)
        assert.are.equal(1, calls, "the killing attack's terminal ran once")
        local gained = (State.players.player2.mastery or 0) - mastery_before
        assert.are.equal(Combat.defeat_mastery(GREED), gained, "the defeat paid its mastery exactly once")
        assert.are.equal("wa", State.current_activation and State.current_activation.unit_id)
    end)
end)

-- =========================================================================
-- Entrap the Mind: Red's Mashr "ec" (active) takes Blue's Disgraced Kinship
-- "en"; Blue's Mashr "o2" (8" down the z axis) is then its enemy.
-- =========================================================================
local function entrap_board()
    card_unit("ec", "player1", { 0, 1, 10 }, MASHR)
    card_unit("en", "player2", { 0, 1, 0 }, KINSHIP)
    card_unit("o2", "player2", { 0, 1, -8 }, MASHR)
    activate("ec")
end

describe("S151 -- Entrap the Mind", function()
    it("E1. as the first action: the charge (at the controller's enemies) and the shift are offered", function()
        entrap_board()
        local done = 0
        assert.is_true(Legacies.resolve_entrap_the_mind("player1", "en", function()
            done = done + 1
        end))
        local d = pending()
        assert.are.equal("action_granted_ap_choose", d.type)
        assert.are.equal("player1", d.player_key)
        assert.is_table(listed_target(d.context, "o2"), "its true owner's unit is now its enemy")
        assert.is_nil(listed_target(d.context, "ec"), "the caster is an ally while controlled")
        assert.is_true(d.context.can_shift == true)
    end)

    it("E2. after a 1-AP move (balance 1) neither is offered, and the door refuses before the debit", function()
        entrap_board()
        Legacies.resolve_entrap_the_mind("player1", "en", function() end)
        local entry = grant_of("en")
        State.resolve_decision({ destination = { 2, 1, 0 } })
        local d = pending()
        assert.are.equal("action_granted_ap_choose", d.type)
        assert.are.equal(1, d.context.ap_budget)
        assert.are.equal(0, #(d.context.charge_targets or {}))
        assert.is_falsy(d.context.can_shift)
        assert.is_false(door("en", "charge", { target_id = "o2" }).valid)
        assert.is_false(door("en", "shift", { destination = { 3, 1, 0 } }).valid)
        assert.are.equal(1, entry.ap_budget, "nothing debited")
        assert.is_falsy(entry.consumed)
    end)

    it("E3. a charge spends the whole balance and control returns", function()
        entrap_board()
        local done = 0
        Legacies.resolve_entrap_the_mind("player1", "en", function()
            done = done + 1
        end)
        local entry = grant_of("en")
        State.resolve_decision({ action = "charge", target_id = "o2" })
        assert.are.equal(0, entry.ap_budget)
        assert.is_true(entry.consumed == true)
        assert.are.equal(1, done)
        assert.are.equal("player2", State.units.en.owner, "control returned")
        assert.is_true(State.units.o2.health < 6, "the charge hit its true owner's unit")
    end)

    it("E4. a shift spends the whole balance and control returns", function()
        entrap_board()
        local done = 0
        Legacies.resolve_entrap_the_mind("player1", "en", function()
            done = done + 1
        end)
        local entry = grant_of("en")
        State.resolve_decision({ action = "shift", destination = { 3, 1, 0 } })
        assert.are.equal(0, entry.ap_budget)
        assert.are.equal(1, done)
        assert.are.equal("player2", State.units.en.owner)
        assert.are.equal(3, State.units.en.position[1])
    end)
end)

-- =========================================================================
-- The human seat: the HUD prompt, the mode toggles, Back, the drags.
-- =========================================================================

---Record UI.setAttribute writes; returns the reader of the LAST value.
local function record_ui()
    local last = {}
    local ui = _G.UI
    local real_set = ui.setAttribute
    ui.setAttribute = function(id, k, v)
        last[id .. "." .. k] = v
        return real_set(id, k, v)
    end
    return function(id, k)
        return last[id .. "." .. k]
    end, function()
        ui.setAttribute = real_set
    end
end

local function show(ctx)
    local read, undo = record_ui()
    local ok, err = pcall(UI_Decision._show_action_granted_ap_choose, {
        type = "action_granted_ap_choose",
        player_key = "player1",
        context = ctx,
    })
    undo()
    assert.is_true(ok, tostring(err))
    return read
end

describe("S151 -- the HUD prompt", function()
    it("H1. with a charge target and the shift: Charge (n) and Shift toggles, End, the text names both", function()
        local read = show({
            unit_id = "ka",
            card_name = KINSHIP,
            ap_budget = 2,
            targets = {},
            charge_targets = { { target_id = "t1", dest = { 0, 1, 6.49 } } },
            can_shift = true,
        })
        assert.are.equal("true", read("enginePromptModeCharge", "active"))
        -- live capture: "Charge (1)" wrapped to "Cha / rge"; the count lives in the charge mode's text
        assert.are.equal("Charge", read("enginePromptModeCharge", "text"))
        assert.are.equal("true", read("enginePromptModeShift", "active"))
        assert.are.equal("Shift", read("enginePromptModeShift", "text"))
        assert.are.equal("End", read("enginePromptBtn1", "text"))
        local text = read("enginePromptText", "text")
        -- review U1: a one-action grant says so (no "AP left")
        assert.is_truthy(text:find("(1 action, 2 AP)", 1, true), text)
        assert.is_nil(text:find("AP left", 1, true), text)
        assert.is_truthy(text:find("move, charge, shift", 1, true), text)
        -- the live capture: only what is available (no target, no skill here)
        assert.is_nil(text:find("attack", 1, true), text)
        assert.is_nil(text:find("skill", 1, true), text)
    end)

    it("H2. without them (Adrenaline Rush): no toggles, the old text", function()
        local read = show({ unit_id = "ka", card_name = KINSHIP, ap_budget = 1, targets = {} })
        assert.are.equal("false", read("enginePromptModeCharge", "active"))
        assert.are.equal("false", read("enginePromptModeShift", "active"))
        local text = read("enginePromptText", "text")
        assert.is_nil(text:find("Charge", 1, true), text)
        assert.is_nil(text:find("Shift", 1, true), text)
    end)

    it("H3. the charge mode: Back, the starred toggle, the drag line, skills hidden", function()
        local read = show({
            unit_id = "ka",
            card_name = KINSHIP,
            ap_budget = 2,
            targets = {},
            charge_targets = { { target_id = "t1", dest = { 0, 1, 6.49 } } },
            can_shift = true,
            charge_mode = true,
            available_skills = { { skill_name = "Onslaught", level = 1, ap_cost = 2 } },
        })
        assert.are.equal("Back", read("enginePromptBtn1", "text"))
        assert.are.equal("★ Charge", read("enginePromptModeCharge", "text"))
        assert.are.equal("false", read("engineSkills", "active"))
        local text = read("enginePromptText", "text")
        assert.is_truthy(text:find(KINSHIP .. ": drag to charge (1 target)", 1, true), text)
    end)

    -- The live capture (S151 live check): the prompt text holds TWO lines. Budget 80 characters, derived:
    -- the panel is 680 px, minus 12 padding, 86 seat badge, 88 Charge toggle, 80 Shift toggle, 72 btn1 (this
    -- prompt narrows it) and 5 x 8 spacing = 302 px for the text. The capture's own line held 95 characters over
    -- two lines in about 332 px of text (the old layout, toggles squeezed to ~35 px), i.e. ~7.0 px a character at
    -- fontSize 14: 302 / 7.0 = 43 a line, 86 for two, minus a 6-character word-wrap margin = 80.
    local BUDGET = 80
    it("H5. every real unit name, every wording and mode, all verbs offered: within the two-line budget", function()
        local names = {}
        for name, card in pairs(CARD_DB) do
            if card.card_type == "unit" or card.card_type == "seeker" then
                names[#names + 1] = name
            end
        end
        assert.is_true(#names > 50, "fixture: CARD_DB units")
        local twelve = {}
        for i = 1, 12 do
            twelve[i] = { target_id = "t" .. i, dest = { 0, 1, 0 } }
        end
        local worst, worst_text = 0, ""
        for _, name in ipairs(names) do
            for _, extra in ipairs({ {}, { ap_balance = true }, { charge_mode = true }, { shift_mode = true } }) do
                local ctx = {
                    unit_id = "nobody",
                    card_name = name,
                    ap_budget = 2,
                    targets = { { unit_id = "e", attack_type = "melee" }, { unit_id = "f", attack_type = "melee" } },
                    available_skills = { { skill_name = "Onslaught", level = 1, ap_cost = 2 } },
                    charge_targets = twelve,
                    can_shift = true,
                }
                for k, v in pairs(extra) do
                    ctx[k] = v
                end
                local text = show(ctx)("enginePromptText", "text")
                if #text > worst then
                    worst, worst_text = #text, text
                end
            end
        end
        assert.is_true(worst <= BUDGET, worst .. " characters: " .. worst_text)
    end)

    it("H6. unavailable verbs are not named: no target, no skill, no SPD", function()
        card_unit("still", "player1", { 0, 1, 0 }, "Arcane Sentinel")
        local read = show({ unit_id = "still", card_name = "Arcane Sentinel", ap_budget = 2, targets = {} })
        local text = read("enginePromptText", "text")
        for _, verb in ipairs({ "attack", "move", "skill", "charge", "shift", "(0)" }) do
            assert.is_nil(text:lower():find(verb, 1, true), verb .. " in: " .. text)
        end
    end)

    it("H7. the toggles get one-line widths here and btn1 is narrowed; any other prompt restores them", function()
        local read = show({
            unit_id = "ka",
            card_name = KINSHIP,
            ap_budget = 2,
            targets = {},
            charge_targets = { { target_id = "t1", dest = { 0, 1, 6.49 } } },
            can_shift = true,
        })
        assert.are.equal("88", read("enginePromptModeCharge", "minWidth"))
        assert.are.equal("80", read("enginePromptModeShift", "minWidth"))
        assert.are.equal("72", read("enginePromptBtn1", "preferredWidth"))
        local read2, undo = record_ui()
        UI_Decision._show_action_choose_action({
            type = "action_choose_action",
            player_key = "player1",
            context = { ap = 2 },
        })
        undo()
        assert.are.equal("140", read2("enginePromptBtn1", "preferredWidth"))
        assert.are.equal("0", read2("enginePromptModeCharge", "minWidth"))
        assert.are.equal("0", read2("enginePromptModeShift", "minWidth"))
    end)

    it("H4. the shift mode: Back, the starred toggle, the no-retaliation line", function()
        local read = show({
            unit_id = "ka",
            card_name = KINSHIP,
            ap_budget = 2,
            targets = {},
            charge_targets = {},
            can_shift = true,
            shift_mode = true,
        })
        assert.are.equal("Back", read("enginePromptBtn1", "text"))
        assert.are.equal("★ Shift", read("enginePromptModeShift", "text"))
        assert.are.equal("false", read("enginePromptModeCharge", "active"))
        assert.is_truthy(read("enginePromptText", "text"):find("drag to shift (no free hits)", 1, true))
    end)
end)

describe("S151 -- the toggles, Back and the drags (the globals the buttons call)", function()
    ---A duck-typed standee of `uid` at `pos`, recording setPositionSmooth.
    local function standee(uid, pos)
        local obj = _tts_mock.make_object({
            guid = State.units[uid].guid,
            type = "Generic",
            getPosition = function()
                return { x = pos[1], y = pos[2], z = pos[3] }
            end,
        })
        obj.getName = function()
            return ""
        end
        obj.setPositionSmooth = function() end
        return obj
    end

    before_each(function()
        Placement.reset()
        State.placement.stage = "done"
    end)

    it("T1. Charge -> the charge mode (2xSPD drag mode), Back -> the plain prompt, nothing spent", function()
        local entry = rush_board()
        run_grant(entry)
        onToggleChargeMode()
        local d = pending()
        assert.are.equal("action_granted_ap_choose", d.type)
        assert.is_true(d.context.charge_mode == true)
        assert.are.equal("granted_ap_charge", Phases._action_mode)
        onDecisionBtn1()
        d = pending()
        assert.are.equal("action_granted_ap_choose", d.type, "Back is not End")
        assert.is_nil(d.context.charge_mode)
        assert.are.equal("granted_ap_move", Phases._action_mode)
        assert.are.equal(2, entry.ap_budget)
        assert.is_falsy(entry.consumed)
        assert.is_falsy(entry.closed)
    end)

    it("T2. Shift -> the shift mode; the toggle again is Back", function()
        local entry = rush_board()
        run_grant(entry)
        onToggleShiftMode()
        assert.is_true(pending().context.shift_mode == true)
        assert.are.equal("granted_ap_shift", Phases._action_mode)
        onToggleShiftMode()
        assert.is_nil(pending().context.shift_mode)
        assert.are.equal(2, entry.ap_budget)
    end)

    it("T3. many toggles never forfeit the grant (a mode re-raise is not a refusal)", function()
        local entry = rush_board()
        run_grant(entry)
        for _ = 1, 12 do
            onToggleChargeMode()
            onDecisionBtn1()
        end
        assert.are.equal("action_granted_ap_choose", pending().type)
        assert.is_falsy(entry.closed)
    end)

    it("T4. in the charge mode a drag of the ally beside the target is a charge", function()
        local entry = rush_board()
        run_grant(entry)
        onToggleChargeMode()
        onObjectDrop("Red", standee("ka", { 0, 1, 6.4 }))
        assert.is_true(entry.consumed == true)
        assert.are.equal(3, State.units.t1.health)
        assert.is_true(rim("ka", "t1") <= 1 + 1e-6)
    end)

    it("T5. in the shift mode a drag out of engagement is a shift: no free hit", function()
        local entry = rush_board()
        run_grant(entry)
        onToggleShiftMode()
        onObjectDrop("Red", standee("ka", { 3, 1, 0 }))
        assert.is_true(entry.consumed == true)
        assert.are.equal(3, State.units.ka.position[1])
        assert.are.equal(10, State.units.ka.health)
    end)

    it("T6. in the plain mode the same drag is a granted MOVE (the free hit is rolled)", function()
        local entry = rush_board()
        run_grant(entry)
        onObjectDrop("Red", standee("ka", { 3, 1, 0 }))
        assert.is_true(entry.consumed == true)
        assert.are.equal(8, State.units.ka.health, "a move out of engagement provokes")
    end)

    it("T7. a click on a red mark in the charge mode charges that target", function()
        local entry = rush_board()
        run_grant(entry)
        onToggleChargeMode()
        local t1 = _tts_mock.make_object({ guid = State.units.t1.guid, type = "Generic" })
        onUnitTargetClick(t1, "Red")
        assert.is_true(entry.consumed == true)
        assert.are.equal(3, State.units.t1.health)
    end)

    it("T8. a drop in reach of two targets raises the pick; a pick button click charges it", function()
        rush_board()
        card_unit("t2", "player2", { 1.7, 1, 8 }, MASHR)
        local entry = grant_of("ka")
        run_grant(entry)
        onToggleChargeMode()
        onObjectDrop("Red", standee("ka", { 0.85, 1, 6.4 }))
        assert.are.equal("action_granted_charge_pick", pending() and pending().type)
        local t2 = _tts_mock.make_object({ guid = State.units.t2.guid, type = "Generic" })
        onUnitTargetClick(t2, "Red")
        assert.is_true(entry.consumed == true)
        assert.are.equal(3, State.units.t2.health)
    end)

    it("T9. the pick's Cancel returns to the charge mode with nothing spent", function()
        rush_board()
        card_unit("t2", "player2", { 1.7, 1, 8 }, MASHR)
        local entry = grant_of("ka")
        run_grant(entry)
        onToggleChargeMode()
        onObjectDrop("Red", standee("ka", { 0.85, 1, 6.4 }))
        onDecisionBtn1()
        assert.are.equal("action_granted_ap_choose", pending().type)
        assert.is_true(pending().context.charge_mode == true)
        assert.are.equal(2, entry.ap_budget)
    end)
end)

-- =========================================================================
-- The bot (Hard only, keys "granted_charge" / "granted_shift").
-- =========================================================================
local function answer_labels(d)
    local out = {}
    for _, a in ipairs(Bot.decision_answers(d)) do
        table.insert(out, tostring(a.label))
    end
    return out
end

local function index_of(list, word)
    for i, w in ipairs(list) do
        if w == word then
            return i
        end
    end
    return nil
end

describe("S151 -- the bot's granted charge and shift", function()
    -- Review U2 (a): the answers ship OFF (Bot.TUNE.GRANTED_CHARGE / GRANTED_SHIFT
    -- false). These examples force them on; B6 pins the default.
    local saved_tune = {}
    before_each(function()
        saved_tune.c, saved_tune.s = Bot.TUNE.GRANTED_CHARGE, Bot.TUNE.GRANTED_SHIFT
        Bot.TUNE.GRANTED_CHARGE, Bot.TUNE.GRANTED_SHIFT = true, true
    end)
    after_each(function()
        Bot.TUNE.GRANTED_CHARGE, Bot.TUNE.GRANTED_SHIFT = saved_tune.c, saved_tune.s
        Bot.TUNE_OFF = {}
        Bot._levels = {}
    end)

    local function free_ally_board()
        card_unit("rc", "player1", { -10, 1, -10 }, MASHR)
        card_unit("ka", "player1", { 0, 1, 0 }, KINSHIP)
        card_unit("t1", "player2", { 0, 1, 8 }, MASHR)
        activate("rc")
        cast("player1", "Unstoppable Rush", { "ka" })
        run_grant(grant_of("ka"))
        return pending()
    end

    it("B1. Hard: a grant with no attack but a charge target answers the charge first", function()
        local d = free_ally_board()
        Bot.set_level("player1", "hard")
        local w = answer_labels(d)
        assert.are.equal("granted charge t1", w[1], table.concat(w, " | "))
    end)

    it("B2. Hard: with a (ranged) attack on the same target, the attack comes first", function()
        card_unit("rc", "player1", { -10, 1, -10 }, MASHR)
        card_unit("sh", "player1", { 0, 1, 0 }, "Woe-Caster Shaman")
        card_unit("t1", "player2", { 0, 1, 4.5 }, MASHR)
        activate("rc")
        cast("player1", "Unstoppable Rush", { "sh" })
        run_grant(grant_of("sh"))
        local d = pending()
        assert.is_table(listed_target(d.context, "t1"), "fixture: t1 is chargeable")
        Bot.set_level("player1", "hard")
        local w = answer_labels(d)
        local ia, ic = index_of(w, "granted attack t1"), index_of(w, "granted charge t1")
        assert.is_number(ia, table.concat(w, " | "))
        assert.is_number(ic, table.concat(w, " | "))
        assert.is_true(ia < ic, table.concat(w, " | "))
    end)

    it("B3. Normal and the switched-off Hard seat never charge (the tuning freeze)", function()
        local d = free_ally_board()
        assert.is_nil(index_of(answer_labels(d), "granted charge t1"), "Normal")
        Bot.set_level("player1", "hard")
        Bot.TUNE_OFF = { player1 = { granted_charge = true } }
        assert.is_nil(index_of(answer_labels(d), "granted charge t1"), "Hard with the key off")
    end)

    it("B4. Hard never charges out of an engagement (the free hits) and never shifts a borrowed unit", function()
        local entry = rush_board()
        run_grant(entry)
        Bot.set_level("player1", "hard")
        local w = answer_labels(pending())
        assert.is_nil(index_of(w, "granted charge t1"), table.concat(w, " | "))
        reset_all()
        entrap_board()
        card_unit("o3", "player2", { 1.6, 1, 0 }, MASHR) -- engaged with the borrowed unit
        Legacies.resolve_entrap_the_mind("player1", "en", function() end)
        Bot.set_level("player1", "hard")
        w = answer_labels(pending())
        assert.is_nil(index_of(w, "granted shift"), table.concat(w, " | "))
    end)

    it("B5. the Hard bot's charge answer plays through: the grant is spent on the charge", function()
        local d = free_ally_board()
        Bot.set_level("player1", "hard")
        local entry = grant_of("ka")
        local first = Bot.decision_answers(d)[1]
        State.resolve_decision(first.value)
        assert.is_true(entry.consumed == true)
        assert.are.equal(3, State.units.t1.health)
    end)
end)

-- =========================================================================
-- The review round (S151 R1). E = engine, U = player-facing.
-- =========================================================================

-- E1: the S93 board (spec/s93_frenzied_stuck_spec.lua): a Paxos Gorehorn whose
-- melee-reach stop the charge DOOR nudges out of reach because an ally touches
-- it. The harness's live-measured bases.
local GOREHORN = "Paxos Gorehorn" -- SPD 8, Frenzied 1
local DEAD = "Dead-at-Arms"
local SENTINEL = "Arcane Sentinel" -- Overwatch, rng 10, no SPD
local RADII = { guid_c = 1.18, guid_t = 0.59, guid_a = 0.59, guid_a2 = 0.59 }
local T_POS = { 2.79, 1, 0 } -- rim 1.02
local A_POS = { 1.771 * 0.5, 1, 1.771 * math.sqrt(3) / 2 } -- touching the charger
-- S248: its mirror at -60 degrees, as on the S93 board now: under the rulebook's
-- landing test (the BASE stays on a traced line, Movement.charge_base_on_traced_line)
-- the charger with one ally steps round to the free side and the charge is legal;
-- the second ally boxes that side in too, so the door refuses every landing on t.
local A2_POS = { 1.771 * 0.5, 1, -1.771 * math.sqrt(3) / 2 }

local function s93_board(opts)
    opts = opts or {}
    card_unit("c", "player1", { 0, 1, 0 }, GOREHORN)
    card_unit("t", "player2", { T_POS[1], T_POS[2], T_POS[3] }, DEAD)
    if not opts.no_ally then
        card_unit("a", "player1", { A_POS[1], A_POS[2], A_POS[3] }, SENTINEL)
        card_unit("a2", "player1", { A2_POS[1], A2_POS[2], A2_POS[3] }, SENTINEL)
    end
    Engagement.update()
    activate("c")
    local entry = { unit_id = "c", action = "ap_action", ap_budget = 2, allow_charge = true, allow_shift = true }
    table.insert(State.current_activation.granted_actions, entry)
    return entry
end

local function with_radii()
    local real_radius
    before_each(function()
        real_radius = Bridge.get_base_radius
        Bridge._base_radius_cache = {}
        Bridge.get_base_radius = function(guid)
            return RADII[guid] or 0.75
        end
    end)
    after_each(function()
        Bridge.get_base_radius = real_radius
        Bridge._base_radius_cache = {}
    end)
end

describe("S151 review -- E1 the offer is the charge door's own predicate", function()
    with_radii()

    it("E1a. on the S93 board the door refuses the landing on t, so t is NOT offered", function()
        local entry = s93_board()
        assert.is_nil((Movement.charge_door_landing("c", "t")), "fixture: the door refuses this landing")
        run_grant(entry)
        assert.is_nil(listed_target(pending().context, "t"))
    end)

    it("E1b. without the ally the door accepts it, and it IS offered at the door landing", function()
        local entry = s93_board({ no_ally = true })
        local land = Movement.charge_door_landing("c", "t")
        assert.is_table(land, "fixture")
        run_grant(entry)
        local ct = listed_target(pending().context, "t")
        assert.is_table(ct)
        assert.are.same(land, ct.dest)
    end)
end)

describe("S151 review -- E2 the active unit's own granted charge counts as its charge", function()
    with_radii()

    it("E2. a Frenzied active unit charging through its own grant is no longer compelled", function()
        local entry = s93_board({ no_ally = true })
        assert.is_true(Actions.frenzied_charge_required("c"), "fixture: compelled before")
        run_grant(entry)
        State.resolve_decision({ action = "charge", target_id = "t" })
        assert.is_true(entry.consumed == true)
        assert.is_true(State.current_activation.charged_this_activation == true)
        assert.is_false(Actions.frenzied_charge_required("c"))
        local r = Actions.end_activation()
        assert.is_true(r.valid, tostring(r.reason))
    end)
end)

describe("S151 review -- E3 alternating refused answers end", function()
    it("E3a. two refused shifts alternated close the grant (per-answer counts)", function()
        local entry = rush_board()
        run_grant(entry)
        for i = 1, 30 do
            local d = pending()
            if not (d and d.type == "action_granted_ap_choose") then
                break
            end
            local dest = (i % 2 == 0) and { 14, 1, 0 } or { 0, 1, -14 }
            State.resolve_decision({ action = "shift", destination = dest })
        end
        assert.is_true(entry.closed == true, "the alternation is bounded")
        assert.is_falsy(entry.consumed)
    end)

    it("E3b. a run of DIFFERENT misdrops never closes it", function()
        local entry = rush_board()
        run_grant(entry)
        for i = 1, 12 do
            State.resolve_decision({ action = "shift", destination = { 14 + i * 0.01, 1, 0 } })
        end
        assert.are.equal("action_granted_ap_choose", pending().type)
        assert.is_falsy(entry.closed)
    end)
end)

describe("S151 review -- E4 reactions nested inside a granted charge / shift", function()
    -- E4a proves the OUTER yield of the charge's move (the drain behind the
    -- Overwatch prompt): the attack does not run while the holder decides. It
    -- does NOT prove the INNER yield around the bundled attack
    -- (_charge_run's `yield(do_charge_attack)`), which only bites when a
    -- continuation in the move's drain leaves a resumes_flow prompt up; no
    -- example here (nor in the older charge specs) builds one -- the verifier
    -- measured that mutation green everywhere.
    it("E4a. an Overwatch holder is offered during the charge move; the attack waits for it", function()
        local entry = rush_board()
        card_unit("ow", "player2", { 6, 1, 6 }, SENTINEL)
        Engagement.update()
        local done = run_grant(entry)
        State.resolve_decision({ action = "charge", target_id = "t1" })
        local d = pending()
        assert.are.equal("overwatch", d and d.type, "the holder is asked")
        assert.are.equal("player2", d.player_key)
        assert.are.equal(6, State.units.t1.health, "the charge attack waits for the reaction")
        State.resolve_decision({ overwatch = false })
        assert.are.equal(3, State.units.t1.health, "then the charge attack resolves")
        assert.is_true(entry.consumed == true)
        assert.are.equal(1, done.n)
    end)

    it("E4b. a granted shift whose line crosses Hazardous takes the tick, once", function()
        Terrain.register_terrain({
            guid = "haz",
            card_name = "Noxious Test",
            position = { 1.5, 0, 0 },
            radius = 0.5,
            regions = {},
            skills = { { name = "Hazardous", level = 3 } },
        })
        local entry = rush_board()
        local done = run_grant(entry)
        State.resolve_decision({ action = "shift", destination = { 3.5, 1, 0 } })
        assert.are.equal(3.5, State.units.ka.position[1])
        assert.are.equal(7, State.units.ka.health, "3 for the crossing, no free hit")
        assert.are.equal(1, done.n)
        assert.is_true(entry.consumed == true)
    end)

    -- E4c ends cleanly but never reaches the nested-stash overwrite (the
    -- verifier measured it green with a plain yield); V10 / V11 below do.
    it("E4c. a Last Wail spirit shot by Overwatch as it moves charges out of an engagement; no freeze", function()
        Legacies.register("player1", "Last Wail")
        card_unit("sp", "player1", { 0, 1, 0 }, GREED, 1)
        card_unit("ow", "player2", { 6, 1, 0 }, SENTINEL)
        card_unit("e2", "player2", { 0, 1, 5.6 }, MASHR) -- the spirit ends its move engaged with it
        card_unit("t3", "player2", { -6, 1, 5 }, MASHR)
        activate("sp")
        local wails, prompts, offered = 0, 0, 0
        State._decision_auto_resolver = function(d)
            if d.type == "overwatch" then
                return { overwatch = true }
            end
            if d.type == "last_wail" then
                wails = wails + 1
                return { last_wail = true }
            end
            if d.type == "action_granted_ap_choose" then
                prompts = prompts + 1
                local ct = d.context.charge_targets or {}
                offered = math.max(offered, #ct)
                if prompts == 1 and #ct > 0 then
                    return { action = "charge", target_id = ct[1].target_id }
                end
                return "end_granted"
            end
            if d.type == "die_roll" then
                return 15
            end
            return nil
        end
        local ok, err = pcall(Phases._action_move, "sp", { 0, 1, 4 })
        assert.is_true(ok, tostring(err))
        assert.are.equal(1, wails, "Last Wail once")
        assert.is_true(offered > 0, "fixture: the dying spirit was offered a charge")
        assert.is_nil(State.units.sp, "the spirit is defeated once its action ends")
        assert.is_false(Legacies._last_wail_active)
        assert.is_nil(Phases._move_continuation, "no stashed continuation left behind")
    end)
end)

describe("S151 review -- U1 the grant budget wording", function()
    it("U1a. Entrap the Mind: the prompt carries ap_balance and the HUD says across actions", function()
        entrap_board()
        Legacies.resolve_entrap_the_mind("player1", "en", function() end)
        local ctx = pending().context
        assert.is_true(ctx.ap_balance == true)
        local read = show(ctx)
        local text = read("enginePromptText", "text")
        assert.is_truthy(text:find("(2 AP to spend)", 1, true), text)
    end)

    it("U1b. Unstoppable Rush: no ap_balance in the context", function()
        local entry = rush_board()
        run_grant(entry)
        assert.is_nil(pending().context.ap_balance)
    end)
end)

describe("S151 review -- U2 the bot", function()
    after_each(function()
        Bot._levels = {}
        Bot.TUNE_OFF = {}
    end)

    it("B6. by default (the keys shipped off) Hard never answers a granted charge", function()
        card_unit("rc", "player1", { -10, 1, -10 }, MASHR)
        card_unit("ka", "player1", { 0, 1, 0 }, KINSHIP)
        card_unit("t1", "player2", { 0, 1, 8 }, MASHR)
        activate("rc")
        cast("player1", "Unstoppable Rush", { "ka" })
        run_grant(grant_of("ka"))
        Bot.set_level("player1", "hard")
        assert.is_nil(index_of(answer_labels(pending()), "granted charge t1"))
    end)

    it("B7. a charge the door refuses is not resent: the bot falls back", function()
        local saved_c = Bot.TUNE.GRANTED_CHARGE
        Bot.TUNE.GRANTED_CHARGE = true
        local real = Actions._granted_charge
        local calls = 0
        Actions._granted_charge = function(_, _, _, refund, cb)
            calls = calls + 1
            refund()
            cb({ valid = false, reason = "spec: refused" })
        end
        card_unit("rc", "player1", { -10, 1, -10 }, MASHR)
        card_unit("ka", "player1", { 0, 1, 0 }, KINSHIP)
        card_unit("t1", "player2", { 0, 1, 8 }, MASHR)
        activate("rc")
        cast("player1", "Unstoppable Rush", { "ka" })
        local entry = grant_of("ka")
        local done = run_grant(entry)
        State.bot_players = { player1 = true }
        Bot.set_level("player1", "hard")
        local ok, err = pcall(function()
            for _ = 1, 60 do
                if done.n > 0 then
                    break
                end
                Bot.tick()
            end
        end)
        Actions._granted_charge = real
        Bot.TUNE.GRANTED_CHARGE = saved_c
        State.bot_players = {}
        assert.is_true(ok, tostring(err))
        assert.are.equal(1, calls, "the refused charge was sent once")
        assert.are.equal(1, done.n, "the grant ended through another answer")
    end)
end)

describe("S151 review -- U3 a drop while the charge pick is up", function()
    before_each(function()
        Placement.reset()
        State.placement.stage = "done"
    end)

    it("U3. is ignored: the standee goes back, the pick stays up", function()
        rush_board()
        card_unit("t2", "player2", { 1.7, 1, 8 }, MASHR)
        local entry = grant_of("ka")
        run_grant(entry)
        onToggleChargeMode()
        local smooth = 0
        local sent = nil
        local function drop_at(pos)
            local obj = _tts_mock.make_object({
                guid = State.units.ka.guid,
                type = "Generic",
                getPosition = function()
                    return { x = pos[1], y = pos[2], z = pos[3] }
                end,
            })
            obj.getName = function()
                return ""
            end
            obj.setPositionSmooth = function(to)
                smooth = smooth + 1
                sent = to
            end
            onObjectDrop("Red", obj)
        end
        drop_at({ 0.85, 1, 6.4 })
        assert.are.equal("action_granted_charge_pick", pending().type)
        smooth = 0
        drop_at({ 3, 1, 3 })
        assert.are.equal("action_granted_charge_pick", pending() and pending().type, "the pick is still up")
        assert.are.equal(1, smooth, "the standee was sent back")
        -- verifier: to where the engine has it, not anywhere
        assert.are.same(State.units.ka.position, sent)
        assert.are.equal(2, entry.ap_budget)
    end)
end)

-- =========================================================================
-- The verifier round (S151 R2): cover for the mutations that stayed green.
-- =========================================================================

describe("S151 verifier -- the charge-drop refusals and the bot defaults", function()
    it("V1. a run of DIFFERENT misdropped charges never closes the grant", function()
        local entry = rush_board()
        run_grant(entry)
        onToggleChargeMode()
        for i = 1, 8 do
            -- beside no chargeable enemy: the drop check refuses it (door_refused, per answer)
            State.resolve_decision({ action = "charge", destination = { 4 + i * 0.01, 1, 3 } })
        end
        assert.are.equal("action_granted_ap_choose", pending().type)
        assert.is_falsy(entry.closed)
        assert.are.equal(2, entry.ap_budget)
    end)

    it("V2. the SAME misdropped charge a fourth time closes it", function()
        local entry = rush_board()
        run_grant(entry)
        for _ = 1, 4 do
            if pending() and pending().type == "action_granted_ap_choose" then
                State.resolve_decision({ action = "charge", destination = { 4, 1, 3 } })
            end
        end
        assert.is_true(entry.closed == true)
    end)

    it("V3. both bot keys ship off: Hard reads neither as tuned", function()
        Bot.set_level("player1", "hard")
        assert.is_false(Bot.tuned("player1", "granted_charge"))
        assert.is_false(Bot.tuned("player1", "granted_shift"))
        Bot._levels = {}
    end)
end)

describe("S151 verifier -- the SPD term of the shared refusal", function()
    it("V4. a unit with no SPD (Arcane Sentinel): no shift offered, and neither door arm runs", function()
        card_unit("rc", "player1", { -10, 1, -10 }, MASHR)
        card_unit("ka", "player1", { 0, 1, 0 }, SENTINEL)
        card_unit("t1", "player2", { 0, 1, 8 }, MASHR)
        activate("rc")
        assert.is_false(type(State.units.ka.stats.spd) == "number", "fixture: no SPD")
        cast("player1", "Unstoppable Rush", { "ka" })
        local entry = grant_of("ka")
        run_grant(entry)
        assert.is_falsy(pending().context.can_shift)
        local real_c, real_s = Actions._granted_charge, Actions._granted_shift
        local ran = 0
        Actions._granted_charge = function(_, _, _, refund, cb)
            ran = ran + 1
            refund()
            cb({ valid = false, reason = "spec" })
        end
        Actions._granted_shift = function(_, _, refund, cb)
            ran = ran + 1
            refund()
            cb({ valid = false, reason = "spec" })
        end
        local r1 = door("ka", "charge", { target_id = "t1" })
        local r2 = door("ka", "shift", { destination = { 1, 1, 0 } })
        Actions._granted_charge, Actions._granted_shift = real_c, real_s
        assert.are.equal("null speed stat", r1.reason)
        assert.are.equal("null speed stat", r2.reason)
        assert.are.equal(0, ran, "refused before the debit: no arm ran")
    end)
end)

describe("S151 verifier -- the granted action attack and the SPD clamp", function()
    it("V5. the attack arm reports a defeat as defeated (and a survivor as not)", function()
        local entry = rush_board()
        State.units.e1.health = 1
        local r = door("ka", "attack", { target_id = "e1" })
        assert.is_true(r.valid)
        assert.is_true(r.defeated == true)
        assert.is_true(entry.consumed == true)
        reset_all()
        rush_board()
        local r2 = door("ka", "attack", { target_id = "e1" })
        assert.is_true(r2.valid)
        assert.is_true(r2.defeated == false)
    end)

    it("V6. a die roll that cannot be prompted refunds the granted attack", function()
        local entry = rush_board()
        Combat._die_override = nil
        Combat._die_override_persist = false
        State._on_pending_decision = function(d)
            if d.type == "die_roll" then
                error("simulated HUD render failure") -- the hook's refusal (actions_spec, Fang's twin)
            end
        end
        local r = door("ka", "attack", { target_id = "e1" })
        State._on_pending_decision = nil
        assert.is_false(r.valid)
        assert.are.equal(2, entry.ap_budget, "refunded")
        assert.is_falsy(entry.consumed)
    end)

    it("V7. a granted shift a little past SPD is clamped onto the SPD circle (6.2 -> 6)", function()
        local entry = rush_board()
        run_grant(entry)
        State.resolve_decision({ action = "shift", destination = { 6.2, 1, 0 } })
        assert.is_true(entry.consumed == true)
        assert.is_true(math.abs(State.units.ka.position[1] - 6) < 1e-6, tostring(State.units.ka.position[1]))
    end)

    it("V8. the active shift is clamped the same way (6.2 -> 6), and it spends 2 AP", function()
        rush_board()
        Phases._action_shift("rc", { -10 + 6.2, 1, -10 })
        assert.is_true(math.abs(State.units.rc.position[1] - -4) < 1e-6, tostring(State.units.rc.position[1]))
        assert.are.equal(0, State.current_activation.ap)
    end)
end)

describe("S151 verifier -- Hazardous: the shift line, not the swept base", function()
    it("V9. a piece the base would clip but the traced line misses gives no tick", function()
        Terrain.register_terrain({
            guid = "haz2",
            card_name = "Noxious Test",
            position = { 1.5, 0, 1.0 },
            radius = 0.5,
            regions = {},
            skills = { { name = "Hazardous", level = 3 } },
        })
        local entry = rush_board()
        run_grant(entry)
        State.resolve_decision({ action = "shift", destination = { 3.5, 1, 0 } })
        assert.is_true(entry.consumed == true)
        assert.are.equal(10, State.units.ka.health, "the line passes beside the piece (rules 6.5): no tick")
    end)
end)

-- The nested stash: Red's Tragedy of Greed moves; Blue's Arcane Sentinel "ow1"
-- is offered Overwatch -- the mover's continuation is now stashed in
-- Phases._move_continuation -- and its shot kills the spirit. Last Wail: the
-- dying spirit's granted action moves it again, into the band of a SECOND
-- Sentinel "ow2" (out of band of the first move), whose Overwatch prompt makes
-- that move yield too -- inside the outer stash. Driven by hand (no
-- auto-resolver): an auto-resolver answers an enqueued Overwatch prompt inline
-- during the fire, a shape no seat can produce (s63 E12), and then nothing
-- ever yields.
local function nested_board()
    Legacies.register("player1", "Last Wail")
    card_unit("sp", "player1", { 0, 1, 0 }, GREED, 1)
    card_unit("ow1", "player2", { 6, 1, 0 }, SENTINEL)
    card_unit("ow2", "player2", { -14, 1, 13 }, SENTINEL)
    card_unit("t3", "player2", { -11, 1, 4 }, MASHR)
    activate("sp")
end

---Drive to the spirit's granted prompt: the move, ow1's shot, Last Wail's Yes.
local function to_the_spirit_prompt()
    Phases._action_move("sp", { 0, 1, 4 })
    assert.are.equal("overwatch", pending() and pending().type, "fixture: ow1 is offered")
    State.resolve_decision({ overwatch = true })
    assert.are.equal("last_wail", pending() and pending().type, "fixture: the shot killed the spirit")
    State.resolve_decision({ last_wail = true })
    assert.are.equal("action_granted_ap_choose", pending() and pending().type)
    assert.is_function(Phases._move_continuation, "fixture: the mover's continuation is stashed")
end

local function the_turn_went_on()
    assert.is_nil(State.units.sp, "the spirit is defeated after its action")
    assert.is_false(Legacies._last_wail_active)
    assert.is_nil(Phases._move_continuation, "no stash left behind")
    local d = pending()
    assert.is_table(d, "the turn did not freeze")
    assert.are.equal("player2", d.player_key)
end

describe("S151 verifier -- a granted charge / shift inside another emitter's stashed move", function()
    it("V10. the spirit's granted CHARGE yields nested inside the outer stash; the turn goes on", function()
        nested_board()
        to_the_spirit_prompt()
        local outer = Phases._move_continuation
        assert.is_table(listed_target(pending().context, "t3"), "fixture: t3 is chargeable")
        State.resolve_decision({ action = "charge", target_id = "t3" })
        local d = pending()
        assert.are.equal("overwatch", d and d.type, "fixture: ow2 is offered during the charge")
        assert.are.equal(6, State.units.t3.health, "the charge attack waits")
        assert.are_not.equal(outer, Phases._move_continuation, "the charge stashed its own continuation")
        State.resolve_decision({ overwatch = false })
        assert.is_true(State.units.t3.health < 6, "then the charge attack resolved")
        the_turn_went_on()
    end)

    it("V11. the spirit's granted SHIFT yields nested inside the outer stash; the turn goes on", function()
        nested_board()
        to_the_spirit_prompt()
        local outer = Phases._move_continuation
        State.resolve_decision({ action = "shift", destination = { -4, 1, 8 } })
        local d = pending()
        assert.are.equal("overwatch", d and d.type, "fixture: ow2 is offered during the shift")
        assert.are_not.equal(outer, Phases._move_continuation, "the shift stashed its own continuation")
        State.resolve_decision({ overwatch = false })
        the_turn_went_on()
    end)
end)
