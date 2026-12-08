-- S201 -- Nar'Tak stage 4: the Seeker unit Nar'Tak Bluebane and its action ability Rushdown.
--
-- Card text: Nar'Tak Bluebane (Unit, Legendary, a Seeker; 10 echo; ACC 4, POW 6/2, RNG --, SPD 8, DEF 11,
-- HP 16): "Rushdown (2AP): This unit performs a charge. If it scores a hit, it may perform a melee attack after
-- the charge resolves. Disruptor 4: During this unit's activation and the activation of enemies within 3",
-- spells your opponents play cost 4 extra echo. Nimble: This unit can move without provoking retaliation."
--
-- Builder's rulings of 2026-12-08 (docs/decisions.md, "Nar'Tak", the owner may overturn):
--   1. Rushdown is a 2 AP action that performs a normal charge through the charge door (every charge rule).
--      A unit with Rushdown may still use the plain Charge.
--   2. "If it scores a hit": a hit or a critical hit on the charge attack. A graze, a critical graze, a cancelled
--      or failed attack, or a charger no longer on the table: no extra attack.
--   3. The extra attack is optional, offered once after the whole charge attack has resolved, costs no AP, may
--      target ANY enemy the unit can melee then, and is a declared attack (as the active unit's Cleave attack).
--   4. No enemy in melee reach: nothing is offered. A decline ends it.
--   5. Usable only when a charge could be declared; the Frenzied "must charge" is satisfied by it; Single Minded
--      forbids it as it forbids a charge.
--
-- Every unit is a REAL CARD_DB row; dice are fixed with Combat._die_override.

require("config")
require("cards")
require("card_id_map")
require("card_id_map_overrides")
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
require("effects.pack_spells_a")
require("terrain")
require("placement")
require("hud_compat")
require("bridge")
require("ui")
require("setup")
require("test_harness")
require("flow")
require("main")
require("game_log")

local PRISTINE_EVENTS = Events.snapshot()

local NARTAK = "Nar'Tak Bluebane"
local RAIDER = "Boneclaw Raider" -- ACC 2, POW 4/2, DEF 12, HP 12, SPD 6, Dash, Nimble
local SIRO = "Siro, Hand of Law" -- DEF 13, HP 16, no damage reduction
local CHARM = "Intemerate Charm" -- Max Health 5, Disruptor 3
local HEAL = "Healing Light" -- channel 2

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
    APSkills.reset()
    Legacies.reset()
    ResolutionStack.reset()
    Bridge._pending_spell_drop = nil
    Phases._move_continuation = nil
    Phases._action_mode = nil
    Phases._charge_skill_armed = nil
    Flow._record = nil
    State.current_phase = "action"
    State.round = 2
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.players.player1.hand = {}
    State.players.player2.hand = {}
    Combat._die_override = nil
    Combat._die_override_persist = false
end

local said
local real_print

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    said = {}
    real_print = _G.printToAll
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
end)

after_each(function()
    _G.printToAll = real_print
    State.set_bot_driving(false)
    Combat._die_override = nil
    Combat._die_override_persist = false
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.pending_decision = nil
    State._decision_queue = {}
    State.bot_players = {}
    Phases._action_mode = nil
    Phases._charge_skill_armed = nil
    Flow._record = nil
    Terrain.reset()
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function chat()
    return table.concat(said, "\n")
end

---A unit from its real CARD_DB row; `extra` appends skills, `drop` names printed skills left out.
local function card_unit(id, owner, pos, card_name, health, extra, drop)
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        if not (drop and drop[s.name]) then
            table.insert(skills, { name = s.name, level = s.level })
        end
    end
    for _, s in ipairs(extra or {}) do
        table.insert(skills, s)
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

local function order_for(uid)
    State.activation_order = {
        last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = State.units[uid].owner
    Engagement.update()
end

---The production seat door: Phases._action_activate raises the action menu.
local function activate_door(uid)
    order_for(uid)
    Phases._action_activate(State.units[uid].owner, uid)
    assert.are.equal("action_choose_action", pending_type(), chat())
end

local function R(uid)
    return Movement.base_radius_of(State.units[uid])
end

---Nar'Tak `N` at the origin, the enemy `E` straight ahead out of melee reach; `opts.f` adds a second enemy `F`
---beside the landing point (in melee reach of the landing, clear of the path). Returns the landing point.
local function board(opts)
    opts = opts or {}
    card_unit("N", "player1", { 0, 1, 0 }, NARTAK, nil, opts.extra, opts.drop)
    card_unit("E", "player2", { 9, 1, 0 }, opts.e_card or RAIDER, opts.e_health)
    local lx = 9 - R("N") - R("E") - 0.3
    if opts.f then
        card_unit("F", "player2", { lx, 1, R("N") + 0.75 + 0.3 }, RAIDER)
        State.units.F.position = { lx, 1, R("N") + R("F") + 0.3 }
    end
    assert.is_true(Movement.validate_charge("N", "E").valid, "fixture: E can be charged")
    return { lx, 1, 0 }
end

---Answer a charge-pick prompt (two enemies touch the drop) with E.
local function pick_e()
    if pending_type() == "action_charge_pick_target" then
        State.resolve_decision({ target_id = "E" })
    end
end

---The human route: the Rushdown button in the skills panel, then the drag (main.lua resolves the drop as
---{ action = "charge", destination }).
local function rushdown_by_seat(dest)
    State.resolve_decision({ action = "skill", skill_name = "Rushdown" })
    assert.are.equal("action_choose_action", pending_type(), chat())
    assert.are.equal("charge", Phases._action_mode, "the Rushdown button enters charge mode")
    State.resolve_decision({ action = "charge", destination = dest })
    pick_e()
end

local function target_ids()
    local out = {}
    for _, t in ipairs((State.pending_decision.context or {}).targets or {}) do
        out[#out + 1] = t.unit_id
    end
    table.sort(out)
    return out
end

-- ===========================================================================
describe("S201 R0 -- Nar'Tak Bluebane and Rushdown are supported", function()
    it("Nar'Tak Bluebane is a CARD_DB Seeker with its printed stats and skills", function()
        local cd = CARD_DB[NARTAK]
        assert.is_table(cd, "Nar'Tak Bluebane is in CARD_DB")
        assert.are.equal("seeker", cd.card_type)
        assert.are.equal("legendary", cd.rank)
        assert.are.equal(10, cd.echo_cost)
        local s = Bridge._map_card_stats(cd)
        assert.are.same({ 4, "6/2", 8, 11, 16 }, { s.acc, s.pow, s.spd, s.def, s.hp })
        assert.is_nil(cd.stats.range, "RNG --: no printed range")
        assert.are.same({ { "Rushdown", 1 }, { "Disruptor", 4 }, { "Nimble", 1 } }, {
            { cd.skills[1].name, cd.skills[1].level },
            { cd.skills[2].name, cd.skills[2].level },
            { cd.skills[3].name, cd.skills[3].level },
        })
    end)

    it("Rushdown is a 2 AP action ability performed through the charge door", function()
        assert.is_table(SKILL_DB["Rushdown"], "Rushdown is in SKILL_DB")
        assert.is_truthy(SKILL_DB["Rushdown"].levels[1]:find("performs a charge", 1, true))
        local def = APSkills.DEFINITIONS["Rushdown"]
        assert.is_table(def)
        assert.are.equal(2, def.ap_cost)
        assert.is_true(def.charge)
        assert.is_true(EffectRegistry.is_skill_implemented("Rushdown"))
    end)
end)

-- ===========================================================================
describe("S201 R1 -- a Rushdown charge that hits offers one extra melee attack", function()
    it("a hit: 2 AP spent (0 left), then the offer names Rushdown and lists the charged enemy", function()
        local dest = board()
        activate_door("N")
        assert.are.equal(2, ap())
        die(10) -- 10 + 4 = 14 >= 12: a hit
        rushdown_by_seat(dest)
        assert.are.equal("cleave_attack", pending_type(), chat())
        local ctx = State.pending_decision.context
        assert.are.equal("Rushdown", ctx.source)
        assert.are.same({ "E" }, target_ids())
        assert.are.equal(0, ap(), "Rushdown costs 2 AP, and the extra attack none")
        assert.are.equal(12 - 6, State.units.E.health, "the charge attack hit for POW 6")
        assert.is_true(State.current_activation.charged_this_activation)
        -- the extra attack: another hit, no AP
        State.resolve_decision({ target_id = "E", attack_type = "melee" })
        assert.is_nil(State.units.E, "the second hit defeated E (6 + 6 >= 12)")
        assert.are.equal("action_choose_action", pending_type(), chat())
        assert.are.equal(0, ap())
    end)

    it("a critical hit offers it too", function()
        local dest = board({ e_card = SIRO })
        activate_door("N")
        die(20)
        rushdown_by_seat(dest)
        assert.are.equal("cleave_attack", pending_type(), chat())
        assert.are.equal("Rushdown", State.pending_decision.context.source)
    end)

    it("a graze offers nothing: the menu returns", function()
        local dest = board()
        activate_door("N")
        die(5) -- 5 + 4 = 9 < 12: a graze
        rushdown_by_seat(dest)
        assert.are.equal("action_choose_action", pending_type(), chat())
        assert.are.equal(12 - 2, State.units.E.health, "the graze dealt POW 2")
        assert.is_falsy(State.current_activation.free_melee_attack)
    end)

    it("a critical graze offers nothing", function()
        local dest = board()
        activate_door("N")
        die(1)
        rushdown_by_seat(dest)
        assert.are.equal("action_choose_action", pending_type(), chat())
    end)

    it("decline: nothing more happens, the menu returns", function()
        local dest = board()
        activate_door("N")
        die(10)
        rushdown_by_seat(dest)
        assert.are.equal("cleave_attack", pending_type())
        State.resolve_decision("decline")
        assert.are.equal("action_choose_action", pending_type(), chat())
        assert.are.equal(6, State.units.E.health, "no second attack")
        assert.is_falsy(State.current_activation.free_melee_attack)
        assert.is_nil(State.current_activation.free_melee_source)
    end)

    it("the extra attack may target another enemy than the charged one", function()
        local dest = board({ f = true })
        activate_door("N")
        die(10)
        rushdown_by_seat(dest)
        assert.are.equal("cleave_attack", pending_type(), chat())
        assert.are.same({ "E", "F" }, target_ids())
        State.resolve_decision({ target_id = "F", attack_type = "melee" })
        assert.are.equal(12 - 6, State.units.F.health, "F was attacked")
        assert.are.equal(12 - 6, State.units.E.health, "E only by the charge")
        -- the grant and its label are spent with the attack (a Cleave it earns is offered as Cleave)
        assert.is_falsy(State.current_activation.free_melee_attack)
        assert.is_nil(State.current_activation.free_melee_source)
        assert.is_nil(Phases._charge_skill_armed, "the button's arm is spent by the charge")
    end)

    it("the charged enemy defeated by the charge: offered on another enemy in reach", function()
        local dest = board({ f = true, e_health = 5 })
        activate_door("N")
        die(10)
        rushdown_by_seat(dest)
        assert.is_nil(State.units.E, "the charge defeated E")
        assert.are.equal("cleave_attack", pending_type(), chat())
        assert.are.same({ "F" }, target_ids())
    end)

    it("no enemy in melee reach after the charge: nothing is offered", function()
        local dest = board({ e_health = 5 })
        activate_door("N")
        die(10)
        rushdown_by_seat(dest)
        assert.is_nil(State.units.E)
        assert.are.equal("action_choose_action", pending_type(), chat())
        assert.is_falsy(State.current_activation.free_melee_attack)
    end)

    it("the bot / agent shape: one charge answer naming the skill, no button press", function()
        local dest = board()
        activate_door("N")
        die(10)
        State.resolve_decision({ action = "charge", destination = dest, skill_name = "Rushdown" })
        assert.are.equal("cleave_attack", pending_type(), chat())
        assert.are.equal("Rushdown", State.pending_decision.context.source)
    end)

    it("the plain Charge is still there and gives no extra attack", function()
        local dest = board()
        activate_door("N")
        die(10)
        State.resolve_decision({ action = "charge", destination = dest })
        assert.are.equal("action_choose_action", pending_type(), chat())
        assert.are.equal(0, ap())
        assert.are.equal(6, State.units.E.health, "the plain charge hit")
    end)

    it("the Charge toggle after the Rushdown button cancels Rushdown (a plain charge follows)", function()
        local dest = board()
        activate_door("N")
        die(10)
        State.resolve_decision({ action = "skill", skill_name = "Rushdown" })
        assert.are.equal("charge", Phases._action_mode)
        onToggleChargeMode({ color = "Red" }) -- off
        assert.is_nil(Phases._action_mode)
        onToggleChargeMode({ color = "Red" }) -- on again: the plain Charge
        assert.are.equal("charge", Phases._action_mode)
        State.resolve_decision({ action = "charge", destination = dest })
        assert.are.equal("action_choose_action", pending_type(), chat())
    end)

    it("answers that are never a valid target: the give-up line names Rushdown, not Cleave", function()
        local dest = board()
        activate_door("N")
        die(10)
        rushdown_by_seat(dest)
        assert.are.equal("cleave_attack", pending_type(), chat())
        for _ = 1, 10 do
            if pending_type() ~= "cleave_attack" then
                break
            end
            State.resolve_decision({ target_id = "NOPE", attack_type = "melee" })
        end
        assert.are.equal("action_choose_action", pending_type(), chat())
        assert.is_truthy(chat():find("[decision] Rushdown: still not a valid target", 1, true), chat())
        assert.is_nil(chat():find("cleave_attack: still not", 1, true), chat())
        assert.is_nil(chat():find("free attack is lost", 1, true), chat())
        assert.is_falsy(State.current_activation.free_melee_attack)
    end)

    it("the extra attack is a declared attack (the attack_declared event fires for it)", function()
        local dest = board()
        activate_door("N")
        die(10)
        rushdown_by_seat(dest)
        local declared = 0
        Events.on("on_attack_declared", function(data)
            if data.attacker_id == "N" then
                declared = declared + 1
            end
        end, { source_id = "s201_spy" })
        State.resolve_decision({ target_id = "E", attack_type = "melee" })
        assert.are.equal(1, declared)
    end)

    it("the chat names Rushdown, and the game log says Nar'Tak used it", function()
        local dest = board()
        activate_door("N")
        die(10)
        local used = {}
        Events.on("on_skill_used", function(data)
            used[#used + 1] = data
        end)
        rushdown_by_seat(dest)
        assert.is_truthy(chat():find("Rushdown", 1, true), chat())
        assert.are.equal(1, #used, "on_skill_used fires once (the game log's line)")
        assert.are.equal("Rushdown", used[1].skill_name)
        assert.are.equal("N", used[1].unit_id)
        assert.are.same({ "E" }, used[1].targets)
    end)
end)

-- ===========================================================================
describe("S201 R7 -- the doors around the charge door", function()
    it("a hit or a critical hit earns it; a graze, a refused or a cancelled attack does not", function()
        assert.is_true(APSkills.charge_skill_hit({ valid = true, result_type = "hit" }))
        assert.is_true(APSkills.charge_skill_hit({ valid = true, result_type = "crit_hit" }))
        assert.is_false(APSkills.charge_skill_hit({ valid = true, result_type = "graze" }))
        assert.is_false(APSkills.charge_skill_hit({ valid = true, result_type = "crit_graze" }))
        assert.is_false(APSkills.charge_skill_hit({ valid = false, result_type = "hit" }))
        assert.is_false(APSkills.charge_skill_hit({ valid = true, cancelled = true, result_type = "hit" }))
        assert.is_false(APSkills.charge_skill_hit(nil))
    end)

    it("a unit that cannot make a melee attack (Ranged Only) is not offered Rushdown", function()
        board()
        activate_door("N")
        assert.are.equal("Rushdown", Phases.usable_charge_skill("N"), "control")
        table.insert(State.units.N.skills, { name = "Ranged Only", level = 1 })
        assert.is_false(APSkills.can_use_skill("N", "Rushdown").valid)
        assert.is_nil(Phases.usable_charge_skill("N"))
    end)

    it("not inside a granted action (it needs the active unit's charge door)", function()
        local why = APSkills.grant_refusal(APSkills.DEFINITIONS.Rushdown, 3, {})
        assert.is_string(why)
    end)

    it("APSkills.use_skill refuses it before any AP is spent (the charge door performs it)", function()
        board()
        activate_door("N")
        local got = nil
        APSkills.use_skill("N", "Rushdown", {}, function(r)
            got = r
        end)
        assert.is_false(got and got.valid)
        assert.are.equal(2, ap())
    end)

    it("the arm is read only in charge mode (the Shift toggle leaves it inert)", function()
        board()
        activate_door("N")
        State.resolve_decision({ action = "skill", skill_name = "Rushdown" })
        assert.are.equal("Rushdown", Phases.armed_charge_skill("N"))
        onToggleShiftMode({ color = "Red" })
        assert.are.equal("shift", Phases._action_mode)
        assert.is_nil(Phases.armed_charge_skill("N"))
    end)

    it("the arm is Nar'Tak's alone: another active unit's plain charge is neither refused nor a Rushdown", function()
        board()
        -- a second friendly unit M with its own enemy G, far from N and E
        card_unit("M", "player1", { 0, 1, -6 }, RAIDER)
        card_unit("G", "player2", { 9, 1, -6 }, RAIDER)
        activate_door("N")
        State.resolve_decision({ action = "skill", skill_name = "Rushdown" })
        assert.are.equal("Rushdown", Phases.armed_charge_skill("N"), "fixture: armed on N")
        -- M becomes the active unit while the module's charge mode (and the stale arm) stay
        State.pending_decision = nil
        State._decision_queue = {}
        State.current_activation = nil
        Phases._action_activate("player1", "M")
        assert.are.equal("action_choose_action", pending_type(), chat())
        assert.are.equal("M", State.current_activation.unit_id)
        Phases._action_mode = "charge"
        Phases._charge_skill_armed = { unit_id = "N", skill_name = "Rushdown" }
        assert.is_nil(Phases.armed_charge_skill("M"), "the arm names N, not M")
        die(10) -- 10 + 2 = 12 >= 12: a hit
        local m_dest = { 9 - R("M") - R("G") - 0.3, 1, -6 }
        local before = #said
        State.resolve_decision({ action = "charge", destination = m_dest })
        if pending_type() == "action_charge_pick_target" then
            State.resolve_decision({ target_id = "G" })
        end
        for i = before + 1, #said do
            assert.is_nil(said[i]:find("Rushdown", 1, true), chat())
        end
        assert.are.equal(12 - 4, State.units.G.health, "M's plain charge hit G for POW 4")
        assert.are_not.equal("cleave_attack", pending_type(), chat())
        assert.is_nil(State.current_activation and State.current_activation.free_melee_source)
    end)

    it("a charger defeated by Counterattack after its hit banks nothing and the turn passes on", function()
        local dest = board({ e_card = "Armored Revenant" })
        State.units.N.health = 1
        activate_door("N")
        die(10) -- N: 10 + 4 = 14 >= 12 a hit; the Revenant's Counterattack: 10 + 2 = 12 >= 11 a hit for 4
        local records = {}
        local real_end = Actions.end_activation
        Actions.end_activation = function(...)
            records[#records + 1] = State.current_activation
            return real_end(...)
        end
        State.resolve_decision({ action = "charge", destination = dest, skill_name = "Rushdown" })
        for _ = 1, 5 do
            local d = State.pending_decision
            if not (d and d.type ~= "action_choose_action" and d.type ~= "action_select_unit") then
                break
            end
            -- accept the Counterattack (and any other optional reaction) when offered
            assert.are_not.equal("cleave_attack", d.type, chat())
            State.resolve_decision("accept")
        end
        Actions.end_activation = real_end
        assert.is_nil(State.units.N, "the Counterattack defeated Nar'Tak: " .. chat())
        assert.are_not.equal("cleave_attack", pending_type(), chat())
        for _, rec in ipairs(records) do
            if type(rec) == "table" then
                assert.is_falsy(rec.free_melee_attack)
                assert.is_nil(rec.free_melee_source)
            end
        end
        local act = State.current_activation
        assert.is_falsy(act and act.free_melee_attack)
        assert.is_nil(act and act.free_melee_source)
        assert.are.equal("player2", State.active_player, "the turn passed to the opponent: " .. chat())
    end)
end)

-- ===========================================================================
describe("S201 R2 -- Rushdown only when a charge could be declared", function()
    it("with 1 AP it is not offered and an answer naming it is refused (no AP spent, no mode)", function()
        board()
        activate_door("N")
        State.current_activation.ap = 1
        local names = {}
        for _, s in ipairs(APSkills.get_available_skills("N")) do
            names[#names + 1] = s.skill_name
        end
        assert.is_falsy(table.concat(names, ","):find("Rushdown", 1, true))
        State.resolve_decision({ action = "skill", skill_name = "Rushdown" })
        assert.are.equal(1, ap())
        assert.is_nil(Phases._action_mode)
        assert.are.equal("action_choose_action", pending_type())
    end)

    it("with 2 AP it is in the skills list the HUD panel shows", function()
        board()
        activate_door("N")
        local names = {}
        for _, s in ipairs(State.pending_decision.context.available_skills or {}) do
            names[#names + 1] = s.skill_name
        end
        assert.is_truthy(table.concat(names, ","):find("Rushdown", 1, true))
    end)

    it("an illegal landing is refused before any AP is spent; Rushdown stays armed", function()
        board()
        activate_door("N")
        State.resolve_decision({ action = "skill", skill_name = "Rushdown" })
        State.resolve_decision({ action = "charge", destination = { 3, 1, 0 } }) -- next to nobody
        assert.are.equal(2, ap())
        assert.are.equal("action_choose_action", pending_type())
        assert.are.equal("charge", Phases._action_mode)
        assert.are.equal("Rushdown", Phases.armed_charge_skill("N"))
    end)

    it("a unit without Rushdown cannot name it on a charge answer", function()
        card_unit("M", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("E", "player2", { 6, 1, 0 }, RAIDER)
        activate_door("M")
        local dest = { 6 - R("M") - R("E") - 0.3, 1, 0 }
        die(10)
        State.resolve_decision({ action = "charge", destination = dest, skill_name = "Rushdown" })
        assert.are.equal(2, ap(), "refused, nothing spent")
        assert.are.equal("action_choose_action", pending_type())
        assert.is_truthy(chat():find("Rushdown", 1, true), chat())
    end)

    it("Single Minded forbids it as it forbids a charge", function()
        local dest = board({ extra = { { name = "Single Minded", level = 1 } } })
        activate_door("N")
        assert.is_true(State.current_activation.single_minded and true or false, "fixture")
        die(10)
        State.resolve_decision({ action = "charge", destination = dest, skill_name = "Rushdown" })
        assert.are.equal(2, ap())
        assert.is_truthy(chat():find("Single Minded", 1, true), chat())
    end)

    it("Frenzied: the Rushdown button passes the 'must charge' gate, and Rushdown discharges it", function()
        local dest = board({ extra = { { name = "Frenzied", level = 1 } } })
        activate_door("N")
        assert.is_true(Actions.frenzied_charge_required("N"), "fixture: compelled")
        assert.is_nil(Phases.action_gate_refusal("N", "charge"))
        die(10)
        rushdown_by_seat(dest)
        assert.are.equal("cleave_attack", pending_type(), chat())
        assert.is_false(Actions.frenzied_charge_required("N"))
    end)
end)

-- ===========================================================================
describe("S201 R3 -- Nimble, Rend and Disruptor on the Rushdown unit", function()
    it("Nimble: leaving an engagement on the Rushdown charge provokes no free hit", function()
        local function run(drop)
            reset_all()
            local dest = board({ drop = drop })
            card_unit("G", "player2", { -(R("N") + 0.75 + 0.2), 1, 0 }, RAIDER)
            Engagement.update()
            assert.is_true(Engagement.is_engaged("N"), "fixture: N is engaged with G")
            activate_door("N")
            local free_hits = 0
            local orig = Combat.resolve_retaliation
            Combat.resolve_retaliation = function(rid, uid, cb, kind)
                if rid == "G" then
                    free_hits = free_hits + 1
                end
                return orig(rid, uid, cb, kind)
            end
            die(10)
            State._on_pending_decision = function(d)
                if d.type == "retaliation_offer" then
                    State.resolve_decision({ retaliate = false })
                end
            end
            State.resolve_decision({ action = "charge", destination = dest, skill_name = "Rushdown" })
            pick_e()
            Combat.resolve_retaliation = orig
            State._on_pending_decision = nil
            return free_hits
        end
        assert.are.equal(0, run(nil), "printed Nimble: no free hit")
        assert.is_true(run({ Nimble = true }) >= 1, "control: without Nimble, G gets its free hit")
    end)

    it("Rend: the extra attack's hit is the second melee hit on the same enemy this activation", function()
        local function run(extra)
            reset_all()
            local dest = board({ e_card = SIRO, extra = extra })
            activate_door("N")
            die(10) -- 14 >= 13
            rushdown_by_seat(dest)
            assert.are.equal("cleave_attack", pending_type(), chat())
            State.resolve_decision({ target_id = "E", attack_type = "melee" })
            return State.units.E and State.units.E.health or 0
        end
        assert.are.equal(16 - 6 - 6, run(nil), "control: two hits of 6")
        assert.are.equal(0, run({ { name = "Rend", level = 4 } }), "6 + 6 + Rend 4 = 16")
    end)

    it("Disruptor 4: an opponent's spell in Nar'Tak's activation costs 4 more; the Charm does not add up", function()
        board()
        activate_door("N")
        assert.are.equal(2 + 4, Spells.get_echo_cost("player2", HEAL))
        assert.are.equal(2, Spells.get_echo_cost("player1", HEAL), "its own side pays the printed price")
        local ok, why = EffectRegistry.equip_attachment("N", CHARM)
        assert.is_true(ok == true, "equip refused: " .. tostring(why))
        assert.are.equal(2 + 4, Spells.get_echo_cost("player2", HEAL), "only the highest Disruptor on one unit")
    end)
end)

-- ===========================================================================
describe("S201 R4 -- reload and undo", function()
    it("the extra attack is Flow class A and a reload at its prompt raises it again, still Rushdown's", function()
        assert.are.equal("A", Flow.CLASS.cleave_attack)
        local dest = board()
        activate_door("N")
        die(10)
        rushdown_by_seat(dest)
        assert.are.equal("cleave_attack", pending_type())
        -- the reload: the VM's prompt is gone, the State (the banked attack) is serialized
        local saved = State.serialize and State.serialize() or nil
        State.pending_decision = nil
        State._decision_queue = {}
        if saved and State.deserialize then
            State.deserialize(saved)
        end
        Flow.reenter_from_state(nil)
        assert.are.equal("cleave_attack", pending_type())
        assert.are.equal("Rushdown", State.pending_decision.context.source)
        State.resolve_decision("decline")
        assert.are.equal("action_choose_action", pending_type())
    end)

    it("a move before Rushdown is no longer undoable once the charge is made", function()
        local dest = board()
        activate_door("N")
        State.current_activation.ap = 3
        State.resolve_decision({ action = "move", destination = { -1, 1, 0 } })
        assert.is_true(State.undo_available and true or false, "fixture: the move is undoable")
        die(5)
        State.resolve_decision({ action = "charge", destination = dest, skill_name = "Rushdown" })
        pick_e()
        assert.are.equal("action_choose_action", pending_type(), chat())
        assert.are.equal(12 - 2, State.units.E.health, "the Rushdown charge was made (a graze)")
        assert.is_falsy(State.undo_available)
    end)
end)

-- ===========================================================================
describe("S201 R5 -- Nar'Tak is recognised as its seat's Seeker", function()
    local make = _tts_mock.make_object

    local function loose(guid, card_id, z)
        return make({
            type = "Card",
            guid = guid,
            getGUID = function()
                return guid
            end,
            getPosition = function()
                return { x = 0, y = 1, z = z }
            end,
            _card_id = card_id,
        })
    end

    it(
        "an imported deck's loose Nar'Tak card is the seat's Seeker; its loose legacy (S207: built) is its Legacy",
        function()
            assert.are.equal(NARTAK, CARD_ID_MAP[18900])
            assert.are.equal("Guise of the Videre", CARD_ID_MAP[19000])
            assert.is_table(CARD_DB["Guise of the Videre"], "S207: the legacy is built")
            local orig = _G.getAllObjects
            _G.getAllObjects = function()
                return { loose("nartak1", 18900, -13), loose("guise1", 19000, -13) }
            end
            Setup.populate_decks_from_table()
            _G.getAllObjects = orig
            assert.are.equal(NARTAK, State.players.player1.seeker_card)
            assert.are.equal("Guise of the Videre", State.players.player1.legacy_card)
            assert.are.equal(20, State.players.player1.echo, "the legacy's echo cost is the starting echo")
            assert.are.same({}, State.players.player1.deck)
            assert.is_falsy(chat():find("does not support yet", 1, true), chat())
            assert.is_falsy(chat():find("no supported legacy", 1, true), chat())
        end
    )

    it("a defeated Nar'Tak goes to the Seeker zone, not the discard", function()
        card_unit("N", "player1", { 0, 1, 0 }, NARTAK, 1)
        card_unit("E", "player2", { 1.7, 1, 0 }, RAIDER)
        State.units.N.health = 0
        Combat.process_defeat("N", "E")
        assert.is_nil(State.units.N)
        local zone = State.players.player1.seeker_zone or {}
        assert.are.equal(NARTAK, zone[#zone])
    end)
end)

-- ===========================================================================
describe("S201 R6 -- the seat's HUD: the skills panel button, the armed line, the extra-attack prompt", function()
    local calls
    local real_set

    before_each(function()
        calls = {}
        real_set = _G.UI.setAttribute
        _G.UI.setAttribute = function(id, attr, val)
            calls[#calls + 1] = { id = id, attr = attr, val = val }
        end
        State._on_pending_decision = function(d)
            UI_Decision.show(d)
        end
    end)

    after_each(function()
        _G.UI.setAttribute = real_set
        State._on_pending_decision = nil
    end)

    ---The last value set on element `id`'s `attr`.
    local function last(id, attr)
        local v = nil
        for _, c in ipairs(calls) do
            if c.id == id and c.attr == attr then
                v = c.val
            end
        end
        return v
    end

    it("the panel lists Rushdown (2 AP); its button arms the drag; the prompt line says so", function()
        local dest = board()
        activate_door("N")
        local slot = nil
        for i = 1, 6 do
            local t = last("engineSkillBtn" .. i, "text")
            if t and t:find("Rushdown", 1, true) then
                slot = slot or i
            end
        end
        assert.is_number(slot, "a skills-panel button names Rushdown")
        assert.are.equal("Rushdown (2 AP)", last("engineSkillBtn" .. slot, "text"))
        _G["onSkillBtn" .. slot .. "Click"](nil)
        assert.are.equal("charge", Phases._action_mode)
        local text = last("enginePromptText", "text") or ""
        assert.truthy(text:find("[RUSHDOWN", 1, true), text)
        assert.are.equal("★ Charge", last("enginePromptModeCharge", "text"))
        -- the drag (main.lua resolves the drop as a plain charge), a hit: the extra-attack prompt
        die(10)
        State.resolve_decision({ action = "charge", destination = dest })
        pick_e()
        assert.are.equal("cleave_attack", pending_type(), chat())
        text = last("enginePromptText", "text") or ""
        assert.truthy(text:find("Rushdown: " .. NARTAK .. " may attack again", 1, true), text)
        assert.is_nil(text:find("CLEAVE", 1, true), text)
        assert.are.equal("Decline", last("enginePromptBtn1", "text"))
        onDecisionBtn1(nil)
        assert.are.equal("action_choose_action", pending_type(), chat())
        assert.are.equal(12 - 6, State.units.E.health, "declined: no second hit")
    end)

    it("the Charge toggle after the Rushdown button: the plain [CHARGE MODE] line", function()
        board()
        activate_door("N")
        State.resolve_decision({ action = "skill", skill_name = "Rushdown" })
        onToggleChargeMode({ color = "Red" }) -- off
        onToggleChargeMode({ color = "Red" }) -- on: the plain Charge
        UI_Decision.show(State.pending_decision)
        local text = last("enginePromptText", "text") or ""
        assert.truthy(text:find("[CHARGE MODE]", 1, true), text)
        assert.is_nil(text:find("RUSHDOWN", 1, true), text)
    end)
end)
