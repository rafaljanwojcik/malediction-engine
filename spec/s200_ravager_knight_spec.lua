-- S200 -- Nar'Tak stage 3: the first two new UNITS, Anga Ravager and Knight of the Takras.
--
-- Card texts:
--   Anga Ravager (Unit, Elite, 6 echo; ACC 4, POW 4/2, RNG 0, SPD 8, DEF 11, HP 14): "Relentless: Damage
--   dealt by this unit cannot be prevented, absorbed, or reduced. Rend 4: Whenever this unit scores a second
--   melee hit against the same enemy during an activation, it deals 4 extra damage."
--   Knight of the Takras (Unit, Basic, 5 echo; ACC 2, POW 4/2, RNG --, SPD 5, DEF 12, HP 12): "Fervor 1
--   (1AP): You may spend up to 1 echo. If you do, this unit performs an attack that deals that much extra
--   damage. Stance 2: Whenever this unit activates, choose one for it to get until the end of the
--   activation: * +2 Accuracy. * +2 Speed."
--
-- Builder's rulings of 2026-12-07 (docs/decisions.md, "Nar'Tak", owner may overturn):
--   1. Fervor's limit is its level (Fervor 1: 1 echo); an over-limit request is refused the way an
--      over-limit Fervor 2 request always was (FV-a' unchanged: spending 0 is not "if you do").
--   2. Stance is mandatory ("choose one"), once per activation, before the unit acts, on every activation
--      the engine has (the normal one through Actions.begin_activation; a sub-activation such as Last Wail's
--      or Entrap the Mind's is a granted action, not an activation). A bot seat no loop answers gets the
--      engine's default pick. A unit that gains Stance mid-activation gets no retroactive choice.
--   3. The buff is the `damage_and_buff` activation effect (named "Stance"), so it ends with the
--      activation on every route (on_activation_end, a defeat / hand-off, a reload with no live activation).
--   4. A reload while the Stance prompt is open makes the default pick (fix round F2: the prompt is
--      mandatory; Flow class B settles it through Templates.settle_lost_choice) and says so in plain words.
--   5. Rend (fix round F1): the SECOND melee hit on the same enemy in an activation only -- one bonus.
--
-- Every unit is a REAL CARD_DB row.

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

local RAVAGER = "Anga Ravager"
local KNIGHT = "Knight of the Takras"
local SIRO = "Siro, Hand of Law" -- Fervor 2, Soul Tithe 3, ACC 3, RNG 6
local RAIDER = "Boneclaw Raider" -- ACC 2, POW 4/2, DEF 12, HP 12, SPD 6
local GUARDIAN = "Gateway Guardian" -- DEF 15, HP 16, Resistance 1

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
    Bridge._pending_spell_drop = nil
    Phases._move_continuation = nil
    Phases._action_mode = nil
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
    Flow._record = nil
    Terrain.reset()
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function chat()
    return table.concat(said, "\n")
end

local function line_with(needle)
    for _, l in ipairs(said) do
        if l:find(needle, 1, true) then
            return l
        end
    end
    return nil
end

---A unit from its real CARD_DB row; `extra` appends skills.
local function card_unit(id, owner, pos, card_name, health, extra)
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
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

---The bare SYNC arm (no continuation: no prompt can be raised).
local function activate_sync(uid)
    order_for(uid)
    local r = Actions.begin_activation(uid)
    assert(r and r.valid ~= false, "activation refused: " .. tostring(r and r.reason))
end

---The production seat door: Phases._action_activate (the async arm).
local function activate_door(uid)
    order_for(uid)
    Phases._action_activate(State.units[uid].owner, uid)
end

local function acc(uid)
    return Combat.effective_stat(uid, "acc")
end

local function spd(uid)
    return Combat.effective_stat(uid, "spd")
end

local function option_values()
    local out = {}
    for _, o in ipairs((State.pending_decision.context or {}).options or {}) do
        table.insert(out, type(o) == "table" and o.value or o)
    end
    return out
end

---Answer the incidental prompts (trigger order) inline; `extra` keyed by type.
local function answer_incidental(extra)
    State._on_pending_decision = function(d)
        local a = extra and extra[d.type]
        if a == nil and d.type == "concurrent_trigger_order" then
            a = {}
        end
        if a ~= nil then
            if type(a) == "function" then
                a = a(d)
            end
            State.resolve_decision(a)
        end
    end
end

-- ===========================================================================
describe("S200 R0 -- the two cards and their skills are supported", function()
    it("Anga Ravager is a CARD_DB unit with its printed stats and Relentless 1 + Rend 4", function()
        local cd = CARD_DB[RAVAGER]
        assert.is_table(cd, "Anga Ravager is in CARD_DB")
        assert.are.equal("unit", cd.card_type)
        assert.are.equal("elite", cd.rank)
        assert.are.equal(6, cd.echo_cost)
        local s = Bridge._map_card_stats(cd)
        assert.are.same({ 4, "4/2", 0, 8, 11, 14 }, { s.acc, s.pow, s.rng, s.spd, s.def, s.hp })
        assert.are.same({ { "Relentless", 1 }, { "Rend", 4 } }, {
            { cd.skills[1].name, cd.skills[1].level },
            { cd.skills[2].name, cd.skills[2].level },
        })
    end)

    it("Knight of the Takras is a CARD_DB unit with no RNG, Fervor 1 and Stance 2", function()
        local cd = CARD_DB[KNIGHT]
        assert.is_table(cd, "Knight of the Takras is in CARD_DB")
        assert.are.equal("unit", cd.card_type)
        assert.are.equal("basic", cd.rank)
        assert.are.equal(5, cd.echo_cost)
        local s = Bridge._map_card_stats(cd)
        assert.are.same({ 2, "4/2", 5, 12, 12 }, { s.acc, s.pow, s.spd, s.def, s.hp })
        assert.is_nil(cd.stats.range, "RNG --: no printed range")
        assert.are.same({ { "Fervor", 1 }, { "Stance", 2 } }, {
            { cd.skills[1].name, cd.skills[1].level },
            { cd.skills[2].name, cd.skills[2].level },
        })
    end)

    it("the level texts the cards print are in SKILL_DB (Rend 4, Fervor 1, Stance 2)", function()
        assert.is_truthy(SKILL_DB["Rend"].levels[4]:find("4 extra damage", 1, true))
        assert.is_truthy(SKILL_DB["Fervor"].levels[1]:find("up to 1 echo", 1, true))
        assert.is_truthy(SKILL_DB["Fervor"].levels[2]:find("up to 2 echo", 1, true), "Fervor 2 stays")
        assert.is_table(SKILL_DB["Stance"], "Stance is in SKILL_DB")
        assert.is_truthy(SKILL_DB["Stance"].levels[2]:find("+2 ACC", 1, true))
        assert.is_true(EffectRegistry.is_skill_implemented("Stance"))
        assert.are.equal("stance", Templates.DEFINITIONS["Stance"].type)
    end)
end)

-- ===========================================================================
describe("S200 R1 -- Anga Ravager: Rend 4, and the Rend bonus is Relentless", function()
    it("two hits on a Resistance 1 Guardian: 4 + 4 + Rend 4, none reduced (16 -> 4)", function()
        card_unit("R", "player1", { 0, 1, 0 }, RAVAGER)
        card_unit("G", "player2", { 1.6, 1, 0 }, GUARDIAN)
        assert.is_true(Combat.validate_melee_attack("R", "G").valid, "fixture: the swing is legal")
        assert.is_true(Combat.is_relentless("R", "G"), "printed Relentless")
        activate_sync("R")
        die(15)
        Actions.perform_attack("R", "G", "melee", function() end)
        assert.are.equal(12, State.units.G.health, "first hit: 4, not 3: " .. chat())
        State.current_activation.ap = 1
        Actions.perform_attack("R", "G", "melee", function() end)
        -- Rend read at 3 would leave 5, at 5 would leave 3; a reduced bonus would leave 5 and reduced hits 7.
        assert.are.equal(4, State.units.G.health, "16 - 4 - 4 - 4: " .. chat())
    end)

    -- S200 fix round (F1, builder's ruling, docs/decisions.md): "scores a second melee hit" is the SECOND
    -- hit only -- one bonus per enemy per activation, never on the third or later hits.
    it("Rend 4 on the second hit only: Onslaught's three hits on one enemy, one bonus", function()
        card_unit("R", "player1", { 0, 1, 0 }, RAVAGER, nil, { { name = "Onslaught", level = 1 } })
        card_unit("T", "player2", { 1.6, 1, 0 }, GUARDIAN, 40)
        State.units.T.max_health = 40
        activate_sync("R")
        die(15)
        local res
        APSkills.use_skill("R", "Onslaught", { "T", "T", "T" }, function(r)
            res = r
        end)
        assert.is_true(res == nil or res.valid ~= false, "Onslaught resolved: " .. chat())
        assert.are.equal(3, Actions.melee_hits_by("R", "T"), "three melee hits counted")
        assert.are.equal(40 - 4 - (4 + 4) - 4, State.units.T.health, chat())
    end)

    it("Rend gained after the second hit: the third hit pays nothing (it is not the second)", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 1.6, 1, 0 }, GUARDIAN, 40)
        State.units.T.max_health = 40
        activate_sync("A")
        die(15)
        Actions.perform_attack("A", "T", "melee", function() end)
        State.current_activation.ap = 2
        Actions.perform_attack("A", "T", "melee", function() end)
        local after_two = State.units.T.health
        EffectRegistry.grant_skill("A", {
            skill_name = "Rend",
            source_id = "s200:rend_late",
            level = 4,
            source_type = "granted",
            owner = "player1",
        })
        State.current_activation.ap = 2
        Actions.perform_attack("A", "T", "melee", function() end)
        assert.are.equal(3, Actions.melee_hits_by("A", "T"))
        -- a Raider's hit on the Resistance 1 Guardian: 4 - 1 = 3, no Rend
        assert.are.equal(after_two - 3, State.units.T.health, chat())
    end)

    it("Rend: a re-fire of on_attack_resolved for the second hit pays nothing again", function()
        card_unit("R", "player1", { 0, 1, 0 }, RAVAGER)
        card_unit("T", "player2", { 1.6, 1, 0 }, GUARDIAN, 40)
        State.units.T.max_health = 40
        activate_sync("R")
        die(15)
        Actions.perform_attack("R", "T", "melee", function() end)
        State.current_activation.ap = 2
        Actions.perform_attack("R", "T", "melee", function() end)
        assert.are.equal(40 - 4 - (4 + 4), State.units.T.health, chat())
        -- the same (second) hit's event again: the counter still reads 2, the bonus is spent
        Events.fire("on_attack_resolved", {
            attacker_id = "R",
            target_id = "T",
            attack_type = "melee",
            result = { result_type = "hit", damage = 4 },
        })
        assert.are.equal(40 - 4 - (4 + 4), State.units.T.health, "no second bonus: " .. chat())
    end)
end)

-- ===========================================================================
describe("S200 R2 -- Fervor reads its level", function()
    local function stance_acc()
        return { ability_choice = "acc" }
    end

    local function door_fervor(uid)
        activate_door(uid)
        assert.are.equal("action_choose_action", pending_type())
        local offered = false
        for _, s in ipairs(State.pending_decision.context.available_skills or {}) do
            if s.skill_name == "Fervor" then
                offered = true
            end
        end
        assert.is_true(offered, "Fervor is offered in the skill menu")
        State.resolve_decision({ action = "skill", skill_name = "Fervor" })
    end

    it("APSkills.echo_max is the bearer's level: Knight 1, Siro 2", function()
        card_unit("kn", "player1", { 0, 1, 0 }, KNIGHT)
        card_unit("si", "player1", { 0, 1, 6 }, SIRO)
        assert.are.equal(1, APSkills.echo_max("kn", "Fervor"))
        assert.are.equal(2, APSkills.echo_max("si", "Fervor"))
        assert.is_nil(APSkills.echo_max("kn", "Soul Tithe"), "not an echo-spending skill")
    end)

    it("Fervor 1: the amount slot offers only 1, with 5 echo; a hit deals 4 + 1", function()
        card_unit("kn", "player1", { 0, 1, 0 }, KNIGHT)
        card_unit("en", "player2", { 1.6, 1, 0 }, RAIDER)
        State.players.player1.echo = 5
        answer_incidental(stance_acc())
        die(15)
        door_fervor("kn")
        assert.are.equal("action_select_spell_target", pending_type())
        State.resolve_decision({ target_id = "en" })
        assert.are.equal("action_select_spell_slot_number", pending_type())
        assert.are.same({ 1 }, option_values())
        State.resolve_decision({ card_name = 1 })
        assert.are.equal(7, State.units.en.health, "12 - (4 + 1)")
        assert.are.equal(4, State.players.player1.echo, "1 echo spent")
        assert.are.equal(1, ap(), "1 AP spent")
    end)

    it("Fervor 1: a composed request for 2 is refused like an over-limit Fervor 2 request", function()
        card_unit("kn", "player1", { 0, 1, 0 }, KNIGHT)
        card_unit("en", "player2", { 1.6, 1, 0 }, RAIDER)
        State.players.player1.echo = 5
        die(15)
        activate_sync("kn")
        local res
        APSkills.use_skill("kn", "Fervor", { "en", 2 }, function(r)
            res = r
        end)
        assert.is_false(res.valid)
        assert.are.equal("invalid echo amount", res.reason)
        assert.are.equal(2, ap(), "the AP is refunded")
        assert.are.equal(5, State.players.player1.echo, "no echo spent")
        assert.are.equal(12, State.units.en.health, "no attack")
    end)

    it("Fervor 2 on Siro is unchanged: {1, 2} offered, a spend of 2 deals 4 + 2", function()
        card_unit("si", "player1", { 0, 1, 0 }, SIRO)
        card_unit("en", "player2", { 2, 1, 0 }, RAIDER)
        State.players.player1.echo = 5
        answer_incidental()
        die(15)
        door_fervor("si")
        State.resolve_decision({ target_id = "en" })
        assert.are.same({ 1, 2 }, option_values())
        State.resolve_decision({ card_name = 2 })
        assert.are.equal(6, State.units.en.health, "12 - (4 + 2)")
        assert.are.equal(3, State.players.player1.echo)
    end)

    it("FV-a' unchanged: a spend of 0 is refused, and with 0 echo Fervor 1 is not offered", function()
        card_unit("kn", "player1", { 0, 1, 0 }, KNIGHT)
        card_unit("en", "player2", { 1.6, 1, 0 }, RAIDER)
        State.players.player1.echo = 3
        activate_sync("kn")
        local res
        APSkills.use_skill("kn", "Fervor", { "en", 0 }, function(r)
            res = r
        end)
        assert.is_false(res.valid)
        assert.are.equal(3, State.players.player1.echo)

        reset_all()
        card_unit("kn", "player1", { 0, 1, 0 }, KNIGHT)
        card_unit("en", "player2", { 1.6, 1, 0 }, RAIDER)
        State.players.player1.echo = 0
        answer_incidental(stance_acc())
        activate_door("kn")
        assert.are.equal("action_choose_action", pending_type())
        for _, s in ipairs(State.pending_decision.context.available_skills or {}) do
            assert.are_not.equal("Fervor", s.skill_name, "not offered with 0 echo")
        end
    end)
end)

-- ===========================================================================
describe("S200 R3 -- Stance: the choice at activation start", function()
    local function board()
        card_unit("kn", "player1", { 0, 1, 0 }, KNIGHT)
        card_unit("en", "player2", { 12, 1, 0 }, RAIDER)
    end

    it("S1. the real door raises ability_choice at the owner's seat before the action menu", function()
        board()
        activate_door("kn")
        assert.are.equal("ability_choice", pending_type())
        local d = State.pending_decision
        assert.are.equal("player1", d.player_key)
        assert.are.equal("Stance", d.context.source)
        assert.are.equal("kn", d.context.unit_id)
        assert.are.equal(KNIGHT, d.context.card_name)
        assert.are.equal(2, #d.context.options)
        assert.are.same({ "acc", "+2 Accuracy" }, { d.context.options[1].key, d.context.options[1].label })
        assert.are.same({ "spd", "+2 Speed" }, { d.context.options[2].key, d.context.options[2].label })
        assert.is_string(d.context.options[1].tooltip)
        assert.are.equal("Stance: choose for " .. KNIGHT, d.context.title)
        assert.are.equal(2, acc("kn"), "nothing applied before the answer")
        assert.are.equal(5, spd("kn"))
    end)

    it("S2. +2 Accuracy: ACC 4 for the activation, SPD unchanged, then the action menu", function()
        board()
        activate_door("kn")
        State.resolve_decision("acc")
        assert.are.equal(4, acc("kn"))
        assert.are.equal(5, spd("kn"))
        assert.are.equal("action_choose_action", pending_type())
        assert.is_truthy(line_with("Stance"), chat())
    end)

    it("S3. +2 Speed: SPD 7, ACC unchanged; a card-pick slot click ({card_name}) is the same answer", function()
        board()
        activate_door("kn")
        State.resolve_decision({ card_name = "spd" })
        assert.are.equal(7, spd("kn"))
        assert.are.equal(2, acc("kn"))
        assert.are.equal("action_choose_action", pending_type())
    end)

    it("S4. mandatory: an answer naming no option takes the default pick, never nothing", function()
        board()
        activate_door("kn")
        local default = State.pending_decision.context.default
        assert.is_true(default == "acc" or default == "spd")
        State.resolve_decision({ auto = true })
        assert.are.equal(2 + ((default == "acc") and 2 or 0), acc("kn"))
        assert.are.equal(5 + ((default == "spd") and 2 or 0), spd("kn"))
        assert.are.equal("action_choose_action", pending_type())
    end)

    it("S5. the buff ends with the activation (on_activation_end)", function()
        board()
        activate_door("kn")
        State.resolve_decision("acc")
        assert.are.equal(4, acc("kn"))
        Actions.end_activation()
        assert.are.equal(2, acc("kn"))
        assert.are.same({}, State.activation_spell_effects)
    end)

    it("S6. the buff ends when the activation ends without on_activation_end (defeat / hand-off route)", function()
        board()
        activate_door("kn")
        State.resolve_decision("spd")
        assert.are.equal(7, spd("kn"))
        State.end_activation_if_active("kn", State.units.kn)
        assert.are.equal(5, spd("kn"))
        assert.are.same({}, State.activation_spell_effects)
    end)

    it("S7. the bearer defeated mid-activation leaves no record behind", function()
        board()
        activate_door("kn")
        State.resolve_decision("acc")
        local done = false
        Combat.apply_damage("kn", 50, { source = "terrain" }, function()
            done = true
        end)
        if State.units.kn and Combat.check_defeat("kn") then
            Combat.process_defeat("kn", nil, function() end)
        end
        assert.is_nil(State.units.kn, "defeated: " .. chat())
        assert.is_true(done)
        assert.are.same({}, State.activation_spell_effects)
    end)

    it("S8. once per activation, and asked again at its next activation", function()
        board()
        local seen = 0
        answer_incidental({
            ability_choice = function()
                seen = seen + 1
                return "acc"
            end,
        })
        activate_door("kn")
        assert.are.equal(1, seen)
        assert.are.equal("action_choose_action", pending_type())
        Actions.end_activation()
        State.pending_decision = nil -- the first activation's menu, answered by its end
        State._decision_queue = {}
        State.units.kn.exhausted = false
        activate_door("kn")
        assert.are.equal(2, seen, chat())
        assert.are.equal(4, acc("kn"), "the second activation's own buff, not two stacked")
    end)

    it("S9. only the bearer's activation asks: an ally or an enemy activating raises nothing", function()
        board()
        card_unit("al", "player1", { 0, 1, 6 }, RAIDER)
        local seen = 0
        local real = State.enqueue_decision
        State.enqueue_decision = function(d)
            if d.type == "ability_choice" then
                seen = seen + 1
            end
            return real(d)
        end
        activate_door("al")
        assert.are.equal("action_choose_action", pending_type())
        Actions.end_activation()
        State.pending_decision = nil
        State._decision_queue = {}
        activate_door("en")
        State.enqueue_decision = real
        assert.are.equal("action_choose_action", pending_type())
        assert.are.equal("en", State.current_activation.unit_id)
        assert.are.equal(0, seen)
    end)

    it("S10. a bot seat no loop drives is not asked: the default pick is applied", function()
        board()
        State.bot_players = { player1 = true }
        State.set_bot_driving(false)
        local default = Templates.stance_default_pick("kn", 2)
        activate_door("kn")
        assert.are_not.equal("ability_choice", pending_type())
        assert.are.equal(2 + ((default == "acc") and 2 or 0), acc("kn"))
        assert.are.equal(5 + ((default == "spd") and 2 or 0), spd("kn"))
    end)

    it("S11. an unrenderable prompt applies the default pick and the activation goes on", function()
        board()
        local default = nil
        State._on_pending_decision = function(d)
            if d.type == "ability_choice" then
                default = d.context.default
                error("no UI")
            end
        end
        activate_door("kn")
        State._on_pending_decision = nil
        assert.is_string(default)
        assert.are.equal(2 + ((default == "acc") and 2 or 0), acc("kn"))
        assert.is_truthy(State.current_activation, "the activation went on")
    end)

    it("S12. a unit that gains Stance mid-activation gets no retroactive choice", function()
        card_unit("ra", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("en", "player2", { 12, 1, 0 }, RAIDER)
        activate_door("ra")
        assert.are.equal("action_choose_action", pending_type())
        EffectRegistry.grant_skill("ra", {
            skill_name = "Stance",
            source_id = "s200:granted",
            level = 2,
            source_type = "granted",
            owner = "player1",
        })
        assert.are.equal("action_choose_action", pending_type(), "no prompt mid-activation")
        assert.are.equal(2, acc("ra"))
    end)

    -- S200 fix round (F3c): the handler reads the unit's own level -- Stance 3 on a unit printing it.
    it("S12b. a unit printing Stance 3: the options read +3, the prompt text +3, the pick gives +3", function()
        card_unit("ra", "player1", { 0, 1, 0 }, RAIDER, nil, { { name = "Stance", level = 3 } })
        card_unit("en", "player2", { 12, 1, 0 }, RAIDER)
        activate_door("ra")
        assert.are.equal("ability_choice", pending_type())
        local ctx = State.pending_decision.context
        assert.are.same({ "+3 Accuracy", "+3 Speed" }, { ctx.options[1].label, ctx.options[2].label })
        assert.is_truthy(tostring(ctx.text):find("+3 ACC", 1, true), tostring(ctx.text))
        assert.is_nil(tostring(ctx.text):find("+2", 1, true), "no level-2 text on a level-3 prompt")
        State.resolve_decision("acc")
        assert.are.equal(2 + 3, acc("ra"))
        assert.is_truthy(line_with("gets +3 Accuracy"), chat())
    end)

    -- S200 fix round (F6): same-name abilities collapse (game_rules section 13; EffectRegistry.is_primary): a
    -- Knight printing Stance 2 and granted Stance 3 is asked ONCE, at 3.
    it("S12c. printed Stance 2 + a granted Stance 3: one prompt, at +3", function()
        card_unit("kn", "player1", { 0, 1, 0 }, KNIGHT)
        card_unit("en", "player2", { 12, 1, 0 }, RAIDER)
        EffectRegistry.grant_skill("kn", {
            skill_name = "Stance",
            source_id = "s200:granted3",
            level = 3,
            source_type = "granted",
            owner = "player1",
        })
        local seen = 0
        answer_incidental({
            ability_choice = function(d)
                seen = seen + 1
                assert.are.equal("+3 Accuracy", d.context.options[1].label)
                return "acc"
            end,
        })
        activate_door("kn")
        assert.are.equal(1, seen, chat())
        assert.are.equal(2 + 3, acc("kn"))
        assert.are.equal("action_choose_action", pending_type())
    end)

    -- S200 fix round (F3d): Stance in the section 14.4 ordering with another activation-start prompt of the
    -- same seat (an ally's Unleash, owned priority 3 like Stance): both are asked, the menu comes once.
    it("S12d. Stance beside an ally's Unleash offer: both asked, the action menu raised exactly once", function()
        card_unit("kn", "player1", { 0, 1, 0 }, KNIGHT)
        card_unit("ul", "player1", { 1.6, 1, 0 }, RAIDER, nil, { { name = "Unleash", level = 1 } })
        card_unit("en", "player2", { 0, 1, 8 }, RAIDER)
        assert.is_true(Movement.is_within("ul", "kn", 1), "fixture: the Unleash bearer is nearby")
        local listed = nil
        for _, h in ipairs(Events._handlers.on_activation_start or {}) do
            if h.description == "Stance" and h.unit_id == "kn" then
                listed = h
            end
        end
        assert.is_table(listed, "Stance listens on on_activation_start")
        assert.are.equal(3, listed.priority, "owned priority 3, as Command Beast / Unleash / Necrophage")
        local seen, menus = {}, 0
        State._on_pending_decision = function(d)
            if d.type == "action_choose_action" then
                menus = menus + 1
                return
            end
            seen[#seen + 1] = d.type
            if d.type == "concurrent_trigger_order" then
                State.resolve_decision({})
            elseif d.type == "ability_choice" then
                State.resolve_decision("acc")
            elseif d.type == "unleash" then
                State.resolve_decision("decline")
            end
        end
        activate_door("kn")
        local got = {}
        for _, t in ipairs(seen) do
            got[t] = (got[t] or 0) + 1
        end
        assert.are.equal(1, got.ability_choice, table.concat(seen, ","))
        assert.are.equal(1, got.unleash, table.concat(seen, ","))
        assert.are.equal(1, menus, "one action menu: " .. table.concat(seen, ","))
        assert.are.equal("action_choose_action", pending_type())
        assert.are.equal(4, acc("kn"))
        assert.is_false(State.units.ul.exhausted == true, "the Unleash was declined")
    end)

    it("S13. the bare SYNC arm (no continuation, no production caller) raises nothing", function()
        board()
        activate_sync("kn")
        assert.is_nil(pending_type())
        assert.are.equal(2, acc("kn"))
    end)

    it("S14. the activation already moved on (the unit gone) when the choice lands: nothing applied", function()
        board()
        activate_door("kn")
        local d = State.pending_decision
        State.end_activation_if_active("kn", State.units.kn)
        State.resolve_decision("acc")
        assert.are.equal(2, acc("kn"))
        assert.is_truthy(d)
        assert.are.same({}, State.activation_spell_effects)
    end)
end)

-- ===========================================================================
describe("S200 R4 -- the default pick (the bot's rule, and an undriven seat's)", function()
    it("an enemy in reach now: +Accuracy", function()
        card_unit("kn", "player1", { 0, 1, 0 }, KNIGHT)
        card_unit("en", "player2", { 1.6, 1, 0 }, RAIDER)
        activate_sync("kn")
        assert.are.equal("acc", Templates.stance_default_pick("kn", 2))
    end)

    it("no enemy in reach, one just past charge range that +2 SPD reaches: +Speed", function()
        -- charge range: 2 x SPD 5 + 1 = 11 rim; +2 SPD: 15 rim. Rim ~13 at centre distance ~14.5.
        card_unit("kn", "player1", { 0, 1, 0 }, KNIGHT)
        card_unit("en", "player2", { 14.5, 1, 0 }, RAIDER)
        activate_sync("kn")
        assert.is_false(Movement.is_within_distance("kn", "en", 11), "fixture: out of charge range now")
        assert.is_true(Movement.is_within_distance("kn", "en", 15), "fixture: in range with +2 SPD")
        assert.are.equal("spd", Templates.stance_default_pick("kn", 2))
    end)

    it("an enemy in reach now beats one that +2 SPD would bring into charge range: +Accuracy", function()
        card_unit("kn", "player1", { 0, 1, 0 }, KNIGHT)
        card_unit("en", "player2", { 1.6, 1, 0 }, RAIDER)
        card_unit("far", "player2", { 0, 1, 14.5 }, RAIDER)
        activate_sync("kn")
        assert.is_false(Movement.is_within_distance("kn", "far", 11), "fixture: out of charge range now")
        assert.is_true(Movement.is_within_distance("kn", "far", 15), "fixture: in range with +2 SPD")
        assert.are.equal("acc", Templates.stance_default_pick("kn", 2))
    end)

    it("an enemy already in charge range (not attackable without moving): +Accuracy", function()
        card_unit("kn", "player1", { 0, 1, 0 }, KNIGHT)
        card_unit("en", "player2", { 8, 1, 0 }, RAIDER)
        activate_sync("kn")
        assert.are.equal("acc", Templates.stance_default_pick("kn", 2))
    end)

    it("no enemy reachable even with +2 SPD: +Accuracy", function()
        card_unit("kn", "player1", { 0, 1, 0 }, KNIGHT)
        card_unit("en", "player2", { 30, 1, 0 }, RAIDER)
        activate_sync("kn")
        assert.are.equal("acc", Templates.stance_default_pick("kn", 2))
    end)

    -- S200 fix round (F3a): the charge bound includes the melee reach (2 x SPD + reach): an enemy past
    -- 2 x SPD but inside 2 x SPD + 1 is in charge range now.
    it("an enemy inside charge range only by the melee reach (rim between 10 and 11): +Accuracy", function()
        card_unit("kn", "player1", { 0, 1, 0 }, KNIGHT)
        card_unit("en", "player2", { 12, 1, 0 }, RAIDER)
        activate_sync("kn")
        assert.is_false(Movement.is_within_distance("kn", "en", 10), "fixture: past 2 x SPD")
        assert.is_true(Movement.is_within_distance("kn", "en", 11), "fixture: inside 2 x SPD + reach")
        assert.are.equal("acc", Templates.stance_default_pick("kn", 2))
    end)

    -- S200 fix round (F3b): the level is read, not 2: with Stance 3 an enemy +2 SPD would not bring into
    -- charge range but +3 does reads +Speed (and the same enemy at level 2 reads +Accuracy).
    it("the level is read: an enemy reachable with +3 SPD but not +2 -- level 3 +Speed, level 2 +Accuracy", function()
        card_unit("kn", "player1", { 0, 1, 0 }, KNIGHT)
        card_unit("en", "player2", { 17.5, 1, 0 }, RAIDER)
        activate_sync("kn")
        assert.is_false(Movement.is_within_distance("kn", "en", 15), "fixture: out of reach with +2 SPD")
        assert.is_true(Movement.is_within_distance("kn", "en", 17), "fixture: in reach with +3 SPD")
        assert.are.equal("spd", Templates.stance_default_pick("kn", 3))
        assert.are.equal("acc", Templates.stance_default_pick("kn", 2))
    end)

    -- S200 fix round (F7): an engaged unit prefers Accuracy, whatever lies beyond.
    it("engaged: +Accuracy even with an enemy that +2 SPD would bring into charge range", function()
        card_unit("kn", "player1", { 0, 1, 0 }, KNIGHT)
        card_unit("en", "player2", { 1.6, 1, 0 }, RAIDER)
        card_unit("far", "player2", { 0, 1, 14.5 }, RAIDER)
        activate_sync("kn")
        local real_targets = Phases._get_valid_attack_targets
        -- the engaging enemy cannot be attacked (say, a Phasing / untargetable unit): the menu lists nothing
        Phases._get_valid_attack_targets = function()
            return {}
        end
        local ok, pick = pcall(Templates.stance_default_pick, "kn", 2)
        Phases._get_valid_attack_targets = real_targets
        assert.is_true(ok, tostring(pick))
        assert.is_true(Engagement.is_engaged("kn"), "fixture: engaged")
        assert.are.equal("acc", pick)
    end)
end)

-- ===========================================================================
describe("S200 R5 -- reload (class B) and the buff across a reload", function()
    local store
    local function deep(v)
        if type(v) ~= "table" then
            return v
        end
        local out = {}
        for k, x in pairs(v) do
            out[k] = deep(x)
        end
        return out
    end

    before_each(function()
        store = {}
        local n = 0
        _G.JSON.encode = function(v)
            n = n + 1
            local key = "S200JSON#" .. n
            store[key] = deep(v)
            return key
        end
        _G.JSON.decode = function(s)
            local v = store[s]
            if v == nil then
                return nil
            end
            return deep(v)
        end
    end)

    local function round_trip()
        local saved = onSave()
        Actions._saved_activation = nil
        Bridge._pending_spell_drop = nil
        Phases._move_continuation = nil
        Phases._action_mode = nil
        Legacies._last_wail_active = false
        SpellsSwift.clear_open_reaction()
        Combat._roll_waiters = {}
        Spells._activation_effects = {}
        Flow._record = nil
        Events.restore(PRISTINE_EVENTS)
        EffectRegistry.reset()
        State._on_pending_decision = nil
        State.init()
        onLoad(saved)
        State._on_pending_decision = nil
        return saved
    end

    it("the class is B", function()
        assert.are.equal("B", Flow.CLASS.ability_choice)
    end)

    -- S200 fix round (F2): Stance is mandatory, so a reload at its prompt makes the choice it would have
    -- defaulted to (the same apply_stance path) instead of leaving the unit with no bonus.
    it("a reload AT the Stance prompt: the default pick is applied, the menu re-derived, one plain notice", function()
        card_unit("kn", "player1", { 0, 1, 0 }, KNIGHT)
        card_unit("en", "player2", { 1.6, 1, 0 }, RAIDER)
        activate_door("kn")
        assert.are.equal("ability_choice", pending_type())
        assert.is_true(State.pending_decision.context.mandatory, "Stance marks its prompt mandatory")
        assert.are.equal("acc", State.pending_decision.context.default, "fixture: an enemy in reach")
        round_trip()
        assert.are.equal("action_choose_action", pending_type())
        assert.are.equal(4, acc("kn"), "+2 Accuracy applied: " .. chat())
        assert.are.equal(5, spd("kn"))
        assert.is_truthy(
            line_with("Reloaded: Red's Stance choice was made automatically: +2 Accuracy."),
            "the notice: " .. chat()
        )
        assert.is_nil(line_with("was abandoned"), chat())
        Actions.end_activation()
        assert.are.equal(2, acc("kn"), "and it ends with the activation")
    end)

    it("a reload AT the Stance prompt with the +Speed default: +2 Speed, named in the notice", function()
        card_unit("kn", "player1", { 0, 1, 0 }, KNIGHT)
        card_unit("en", "player2", { 14.5, 1, 0 }, RAIDER)
        activate_door("kn")
        assert.are.equal("spd", State.pending_decision.context.default, "fixture: just past charge range")
        round_trip()
        assert.are.equal(7, spd("kn"), chat())
        assert.are.equal(2, acc("kn"))
        assert.is_truthy(line_with("Reloaded: Red's Stance choice was made automatically: +2 Speed."), chat())
    end)

    -- Seeded (no player route arms a Stance record before the prompt is answered): the settle never stacks a
    -- second Stance bonus on a unit that already has one this activation; it reads as abandoned.
    it("a reload AT the prompt with a Stance record already armed for the unit: nothing more, abandoned", function()
        card_unit("kn", "player1", { 0, 1, 0 }, KNIGHT)
        card_unit("en", "player2", { 1.6, 1, 0 }, RAIDER)
        activate_door("kn")
        assert.are.equal("ability_choice", pending_type())
        Templates.apply_stance("kn", "spd", 2)
        round_trip()
        assert.are.equal(7, spd("kn"), chat())
        assert.are.equal(2, acc("kn"), "no second Stance bonus")
        assert.is_truthy(line_with("Reloaded: Red's Stance choice was abandoned."), chat())
    end)

    it("a reload AT the prompt of a Stance 3 unit applies +3 (the level rides on the prompt)", function()
        card_unit("ra", "player1", { 0, 1, 0 }, RAIDER, nil, { { name = "Stance", level = 3 } })
        card_unit("en", "player2", { 1.6, 1, 0 }, RAIDER)
        activate_door("ra")
        assert.are.equal("ability_choice", pending_type())
        round_trip()
        assert.are.equal(2 + 3, acc("ra"), chat())
        assert.is_truthy(line_with("Reloaded: Red's Stance choice was made automatically: +3 Accuracy."), chat())
    end)

    it("a reload AFTER the choice: the buff is rebuilt for the live activation", function()
        card_unit("kn", "player1", { 0, 1, 0 }, KNIGHT)
        card_unit("en", "player2", { 12, 1, 0 }, RAIDER)
        activate_door("kn")
        State.resolve_decision("spd")
        assert.are.equal(7, spd("kn"))
        round_trip()
        assert.are.equal(7, spd("kn"), "rehydrated: " .. chat())
        Actions.end_activation()
        assert.are.equal(5, spd("kn"))
    end)
end)
