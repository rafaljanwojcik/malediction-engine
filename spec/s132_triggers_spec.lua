-- S132 -- the triggers of the July 2026 FAQ that S128 / S130 / S131 ran out of
-- budget for (docs/reference/faq_july2026_engine_check.md section 1f).
-- Authority: card text > the official rulebook / FAQ (docs/reference/
-- faq_july2026.md) > the owner's rulings ("FAQ is above my rulings", owner
-- 2026-11-15) > older recorded rulings. One `describe` per item; every unit and
-- item is a REAL CARD_DB row; each describe quotes the entry it pins.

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
require("flow")
require("main")

local PRISTINE_EVENTS = Events.snapshot()

local RAIDER = "Boneclaw Raider" -- ACC 2, DEF 12, HP 12, POW 4/2, Dash, Nimble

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
    Phases._move_continuation = nil
    Phases._action_mode = nil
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
    Combat._die_override = nil
    Combat._die_override_persist = false
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.pending_decision = nil
    State._decision_queue = {}
    State.bot_players = {}
    Terrain.reset()
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function chat()
    return table.concat(said, "\n")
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
    EffectRegistry.register_unit_skills(id)
    return id
end

local function activate(uid, on_done)
    State.activation_order = {
        last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = State.units[uid].owner
    Engagement.update()
    Actions.begin_activation(uid, on_done)
end

local function die(v)
    Combat._die_override = v
    Combat._die_override_persist = true
end

local function pending_type()
    return State.pending_decision and State.pending_decision.type or nil
end

-- ===========================================================================
local RAPTOR = "Bloodfeast Raptor" -- Clumsy, Dire 3, Flying, Hit and Run

describe("S132 HR -- HIT AND RUN: a defeat by an ability, outside the unit's own activation", function()
    -- SKILL_DB["Hit and Run"]: "Whenever this unit defeats an enemy, it may
    -- perform a free move." SKILL_DB["Dire"] level 3: "Whenever an enemy engaged
    -- with this unit activates, that enemy suffers 3 damage."
    -- July 2026 FAQ p27, HIT AND RUN: "Q: Can a unit trigger this ability even if
    -- it is not its activation? (Such as playing the Adrenaline Rush spell)
    -- A: Yes." / "Q: Can abilities (such as Dire) trigger this ability? A: Yes."
    it("HR3. an enemy activating next to the Raptor dies to Dire: the Raptor's owner is offered the move", function()
        card_unit("R", "player1", { 0, 1, 0 }, RAPTOR)
        card_unit("E", "player2", { 1.6, 1, 0 }, RAIDER, 3)
        assert.is_truthy(EffectRegistry.has_skill("R", "Dire"), "fixture: printed Dire")
        assert.is_truthy(EffectRegistry.has_skill("R", "Hit and Run"), "fixture: printed Hit and Run")
        local started = false
        activate("E", function()
            started = true
        end)
        assert.is_nil(State.units.E, "Dire defeated the activating enemy: " .. chat())
        assert.are.equal("action_granted_move", pending_type(), chat())
        assert.are.equal("player1", State.pending_decision.player_key, "offered to the Raptor's owner")
        assert.are.equal("R", State.pending_decision.context.unit_id)
        assert.are.equal("Hit and Run", State.pending_decision.context.title)
        assert.is_false(started, "the activation start waits for the answer")
        State.resolve_decision({ destination = { 4, 1, 0 } })
        assert.are.equal(4, State.units.R.position[1], "the free move happened: " .. chat())
        assert.are_not.equal("action_granted_move", pending_type(), "one move per defeat")
        assert.is_true(started, "the activation-start drain completed")
    end)

    it("HR4. a Dire hit that does not defeat offers nothing", function()
        card_unit("R", "player1", { 0, 1, 0 }, RAPTOR)
        card_unit("E", "player2", { 1.6, 1, 0 }, RAIDER, 6)
        activate("E", function() end)
        assert.are.equal(3, State.units.E.health)
        assert.are_not.equal("action_granted_move", pending_type())
    end)

    it("HR6. a Counterattack kill during the ENEMY's activation: the defender's owner is offered the move", function()
        card_unit("v", "player2", { 1.6, 1, 0 }, "Armored Revenant") -- Cleave, Counterattack
        local ok = EffectRegistry.equip_attachment("v", "Scout's Boots", nil, { reason = "transfer" })
        assert.is_true(ok and true or false, "fixture: Scout's Boots (Hit and Run)")
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER, 1)
        activate("a")
        die(15)
        Actions.perform_attack("a", "v", "melee", function() end)
        assert.is_nil(State.units.a, "the retaliation defeated the attacker: " .. chat())
        assert.are.equal("action_granted_move", pending_type(), chat())
        assert.are.equal("player2", State.pending_decision.player_key)
        assert.are.equal("v", State.pending_decision.context.unit_id)
    end)

    it("HR7. an ALLY defeated by the bearer's splash is not 'an enemy': no move; an enemy is", function()
        card_unit("s", "player1", { 0, 1, 0 }, "Sek'Takar, Scarred Arsonist") -- Bombardment 3
        local ok = EffectRegistry.equip_attachment("s", "Scout's Boots", nil, { reason = "transfer" })
        assert.is_true(ok and true or false, "fixture: Scout's Boots (Hit and Run)")
        card_unit("t", "player2", { 6, 1, 0 }, RAIDER)
        card_unit("f", "player1", { 7.6, 1, 0 }, RAIDER, 3)
        activate("s")
        die(15)
        local cb = false
        APSkills.use_skill("s", "Bombardment", { "t" }, function()
            cb = true
        end)
        assert.is_nil(State.units.f, "the splash defeated the ally: " .. chat())
        assert.are_not.equal("action_granted_move", pending_type(), "an ally is not an enemy")
        assert.is_true(cb)
    end)

    it("HR5. an attack kill is still offered exactly once (the defeat is not counted twice)", function()
        card_unit("R", "player1", { 0, 1, 0 }, RAPTOR)
        card_unit("E", "player2", { 1.6, 1, 0 }, RAIDER, 1)
        activate("R")
        die(15)
        local cb = false
        Actions.perform_attack("R", "E", "melee", function()
            cb = true
        end)
        assert.are.equal("action_granted_move", pending_type(), chat())
        assert.is_false(cb)
        State.resolve_decision("decline")
        assert.is_true(cb, "no second offer: " .. tostring(pending_type()))
    end)
end)

-- ===========================================================================
local ROGARTH = "Rogarth, the Breaker" -- Cleave, Dash, Devastate 2; POW 6/2
local SCOUTS_BOOTS = "Scout's Boots" -- attachment: Hit and Run, Speed 2
local REVENANT = "Armored Revenant" -- Cleave, Counterattack; HP 12
local KNIGHT = "Knight of Astaris" -- Protection 1, Shield Wall 1

local function equip(uid, item)
    local ok, why = EffectRegistry.equip_attachment(uid, item, nil, { reason = "transfer" })
    assert.is_true(ok and true or false, "fixture: equip " .. item .. ": " .. tostring(why))
end

---The key of the `concurrent_trigger_order` option whose label starts with `name`.
local function option_key(name)
    local d = State.pending_decision
    assert.are.equal("concurrent_trigger_order", d and d.type, chat())
    for _, o in ipairs(d.context.options) do
        if tostring(o.label):sub(1, #name) == name then
            return o.value
        end
    end
    error("no option " .. name)
end

describe("S132 CL -- CLEAVE: an ordered trigger of the killing attack", function()
    -- SKILL_DB["Cleave"]: "Whenever this unit defeats a nearby enemy with a melee
    -- attack, it may perform a free melee attack." July 2026 FAQ p27, CLEAVE:
    -- "A: No. The unit must perform their free attack action immediately after
    -- defeating said enemy." FAQ p35, CLEAVE + HIT AND RUN: "If a unit with
    -- Cleave and Hit and Run defeats an enemy that it was engaged with, can I
    -- choose the order in which both abilities would resolve? A: Yes." ...
    -- "I am engaged to two enemies and I defeat one, then I choose to attack from
    -- Cleave, and defeat the other one. Can I then perform 2 moves due to my Hit
    -- and Run being resolved twice? A: Yes." Rulebook 14.4 (game_rules.md):
    -- "Same owner -> owner chooses resolution order."
    local function board(d2_health)
        card_unit("c", "player1", { 0, 1, 0 }, ROGARTH)
        equip("c", SCOUTS_BOOTS)
        card_unit("d1", "player2", { 1.6, 1, 0 }, RAIDER, 1)
        card_unit("d2", "player2", { -1.6, 1, 0 }, RAIDER, d2_health)
        assert.is_truthy(EffectRegistry.has_skill("c", "Hit and Run"), "fixture: Hit and Run from the boots")
        activate("c")
        die(15) -- 15 + ACC vs DEF 12: a hit for 6
    end

    it("CL1. Cleave and Hit and Run: the owner orders them; Cleave first raises the free attack at once", function()
        board(12)
        local cb = false
        Actions.perform_attack("c", "d1", "melee", function()
            cb = true
        end)
        assert.is_nil(State.units.d1)
        assert.are.equal("player1", State.pending_decision.player_key)
        State.resolve_decision(option_key("Cleave"))
        assert.are.equal("cleave_attack", pending_type(), chat())
        assert.is_false(cb, "inside the killing attack, not after it")
        State.resolve_decision({ target_id = "d2", attack_type = "melee" })
        assert.are.equal(12 - 6, State.units.d2.health, chat())
        assert.are.equal("action_granted_move", pending_type(), "then Hit and Run: " .. chat())
        State.resolve_decision("decline")
        assert.is_true(cb)
        assert.is_not_true(State.current_activation.free_melee_attack, "never banked")
    end)

    it("CL2. Hit and Run first: the move, then the free attack", function()
        board(12)
        Actions.perform_attack("c", "d1", "melee", function() end)
        State.resolve_decision(option_key("Hit and Run"))
        assert.are.equal("action_granted_move", pending_type(), chat())
        State.resolve_decision("decline")
        assert.are.equal("cleave_attack", pending_type(), chat())
        State.resolve_decision("decline")
        assert.is_nil(State.pending_decision and State.pending_decision.type == "cleave_attack" or nil)
    end)

    it("CL3. the Cleave attack defeats the second enemy: both trigger again -- two moves in all", function()
        board(1)
        local moves = 0
        Actions.perform_attack("c", "d1", "melee", function() end)
        State.resolve_decision(option_key("Cleave"))
        State.resolve_decision({ target_id = "d2", attack_type = "melee" })
        assert.is_nil(State.units.d2, chat())
        -- the Cleave attack's own triggers: ordered again
        State.resolve_decision(option_key("Hit and Run"))
        for _ = 1, 6 do
            local t = pending_type()
            if t == "action_granted_move" then
                moves = moves + 1
                State.resolve_decision("decline")
            elseif t == "cleave_attack" or t == "concurrent_trigger_order" then
                State.resolve_decision("decline")
            end
        end
        assert.are.equal(2, moves, chat())
    end)
end)

describe("S132 CPC -- CLEAVE + PROTECTION + COUNTERATTACK: the initiative player chooses", function()
    -- July 2026 FAQ p35, CLEAVE + PROTECTION + COUNTERATTACK: "Q: If a unit with
    -- Cleave attacks and hits an enemy with Counterattack, and a second enemy that
    -- is nearby the attacker is defeated as a result of using Protection to absorb
    -- the damage from the hit, therefore triggering both Cleave and Counterattack,
    -- which of these abilities resolve first? A: The player with initiative
    -- chooses." Rulebook 14.4: "Different owners -> initiative player chooses
    -- WHICH PLAYER resolves ALL their effects first."
    local function board()
        card_unit("c", "player1", { 0, 1, 0 }, ROGARTH)
        card_unit("d", "player2", { 1.6, 1, 0 }, REVENANT)
        card_unit("k", "player2", { 1.0, 1, 1.4 }, KNIGHT, 2)
        State.initiative = "player2" -- the DEFENDER's seat holds initiative
        activate("c")
        -- the Knight absorbs; then the resolver steps aside so the order prompt
        -- stays pending for the seat (an auto-resolver answers every decision)
        State._decision_auto_resolver = function(d)
            if d.type == "damage_absorb" then
                State._decision_auto_resolver = nil
                return { absorb = true }
            end
            return nil
        end
        die(15)
    end

    it("CPC1. the initiative seat is asked which side resolves first; the attacker's side: Cleave first", function()
        board()
        local cb = false
        Actions.perform_attack("c", "d", "melee", function()
            cb = true
        end)
        assert.is_nil(State.units.k, "the Knight's absorb defeated it: " .. chat())
        assert.is_truthy(State.units.d, "the defender survived the overflow")
        assert.are.equal("concurrent_trigger_side", pending_type(), chat())
        assert.are.equal("player2", State.pending_decision.player_key, "the initiative player")
        State.resolve_decision("player1")
        assert.are.equal("cleave_attack", pending_type(), "Cleave before the Counterattack: " .. chat())
        local c_health = State.units.c.health
        State.resolve_decision("decline")
        assert.is_true(State.units.c.health < c_health, "then the Counterattack: " .. chat())
        assert.is_true(cb)
    end)

    it("CPC2. the defender's side first: the Counterattack, then Cleave", function()
        board()
        Actions.perform_attack("c", "d", "melee", function() end)
        assert.are.equal("concurrent_trigger_side", pending_type(), chat())
        local c_health = State.units.c.health
        State.resolve_decision("player2")
        assert.is_true(State.units.c.health < c_health, "the Counterattack first: " .. chat())
        assert.are.equal("cleave_attack", pending_type(), chat())
    end)
end)

-- ===========================================================================
local SEKTAKAR = "Sek'Takar, Scarred Arsonist" -- Bombardment 3, Pinpoint; ACC 3, POW 5/3, RNG 8
local TRAPJAW = "Trapjaw Chain" -- relic: Pull 6

describe("S132 BP -- BOMBARDMENT + PULL: the owner chooses the order", function()
    -- SKILL_DB["Bombardment"]: "This unit performs a ranged attack. On a hit, it
    -- deals 3 damage to each other unit within 3 inches of the defender."
    -- SKILL_DB["Pull"]: "Whenever this unit scores a ranged hit, it may pull the
    -- defender up to N inches." July 2026 FAQ p33, BOMBARDMENT + PULL: "Q: If a
    -- unit with Pull performs the Bombardment action and scores a hit, does its
    -- owner choose in which order both abilities resolve? A: Yes."
    local function board()
        card_unit("s", "player1", { 0, 1, 0 }, SEKTAKAR)
        equip("s", TRAPJAW)
        card_unit("t", "player2", { 6, 1, 0 }, RAIDER)
        card_unit("n", "player2", { 7.6, 1, 0 }, RAIDER)
        assert.is_truthy(EffectRegistry.has_skill("s", "Pull"), "fixture: Pull from the Trapjaw Chain")
        assert.is_true(Movement.is_within("t", "n", 3), "fixture: n is splashed")
        activate("s")
        die(15) -- 15 + 3 vs DEF 12: a hit for 5
    end

    it("BP1. on the hit the owner is asked; Pull first: the pull is offered before the splash lands", function()
        board()
        local cb = false
        APSkills.use_skill("s", "Bombardment", { "t" }, function()
            cb = true
        end)
        assert.are.equal(12 - 5, State.units.t.health, chat())
        assert.are.equal("player1", State.pending_decision and State.pending_decision.player_key)
        State.resolve_decision(option_key("Pull"))
        assert.are.equal("pull_decision", pending_type(), chat())
        assert.are.equal(12, State.units.n.health, "the splash waits for the pull")
        State.resolve_decision(0)
        assert.are.equal(12 - 3, State.units.n.health, "then the splash: " .. chat())
        assert.are.equal(12 - 5, State.units.t.health, "the defender is not splashed")
        assert.is_true(cb)
    end)

    it("BP2. Bombardment first: the splash lands, then the pull is offered", function()
        board()
        APSkills.use_skill("s", "Bombardment", { "t" }, function() end)
        State.resolve_decision(option_key("Bombardment"))
        assert.are.equal(12 - 3, State.units.n.health, chat())
        assert.are.equal("pull_decision", pending_type(), chat())
    end)
end)

-- ===========================================================================
describe("S132 CB -- CATACLYSMIC BLAST: the caster chooses the order of the damage", function()
    -- CARD_DB["Cataclysmic Blast"]: "Choose a single point on the battlefield.
    -- Deal 5 damage to all units within 3 inches of that point." July 2026 FAQ
    -- p17, CATACLISMIC BLAST: "Q: When multiple units suffer damage from this
    -- spell, who decides the order in which the damage is dealt to each unit?
    -- A: The player who played the spell."
    local function board()
        card_unit("c", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("a", "player2", { 10, 1, 1 }, RAIDER)
        card_unit("b", "player2", { 10, 1, -1 }, RAIDER)
        activate("c")
        State.players.player1.echo = 20
        State.players.player1.hand = { "Cataclysmic Blast" }
    end

    it("CB1. the caster picks the next unit, one at a time; each is damaged as it is picked", function()
        board()
        local order = {}
        Events.on("on_damage_dealt", function(p)
            order[#order + 1] = p.target_id
        end, { source_id = "s132_cb_spy", priority = 5 })
        Spells.play_spell("player1", "Cataclysmic Blast", { { 10, 1, 0 } })
        local d = State.pending_decision
        assert.are.equal("action_select_spell_target", d and d.type, chat())
        assert.are.equal("player1", d.player_key, "the player who played the spell")
        assert.are.equal("Cataclysmic Blast", d.context.card_name)
        assert.are.equal(2, #d.context.valid_targets)
        assert.are.equal(12, State.units.a.health, "nothing dealt before the pick")
        State.resolve_decision({ target_id = "b" })
        assert.are.equal(12 - 5, State.units.b.health, chat())
        -- one unit left: no prompt, it is dealt at once
        assert.are.equal(12 - 5, State.units.a.health, chat())
        assert.are.same({ "b", "a" }, order, "the caster's order")
    end)

    it("CB1b. the other order", function()
        board()
        local order = {}
        Events.on("on_damage_dealt", function(p)
            order[#order + 1] = p.target_id
        end, { source_id = "s132_cb_spy", priority = 5 })
        Spells.play_spell("player1", "Cataclysmic Blast", { { 10, 1, 0 } })
        State.resolve_decision({ target_id = "a" })
        assert.are.same({ "a", "b" }, order, chat())
    end)

    -- S202 fix round (F3): Spells._damage_in_caster_order gained `opts` for Tremor; the spell's own call passes none,
    -- so its prompt, its context and the defeat it causes read exactly as before (no killer unit: a spell's defeat is
    -- credited to nobody, Combat.process_defeat(id, nil, ...)).
    it("CB3. the spell's own call is unchanged: its prompt text, no order_pick, and no killer on a defeat", function()
        board()
        State.units.a.health = 5 -- the blast defeats it
        local killers = {}
        local real_pd = Combat.process_defeat
        Combat.process_defeat = function(uid, killer_id, ...)
            killers[#killers + 1] = { uid = uid, killer = killer_id == nil and "nil" or killer_id }
            return real_pd(uid, killer_id, ...)
        end
        local defeated = {}
        Events.on("on_unit_defeated", function(p)
            defeated[#defeated + 1] = { uid = p.unit_id, killer = p.killer_id == nil and "nil" or p.killer_id }
        end, { source_id = "s132_cb3_spy", priority = 5 })
        local ok, err = pcall(function()
            Spells.play_spell("player1", "Cataclysmic Blast", { { 10, 1, 0 } })
            local d = State.pending_decision
            assert.are.equal("action_select_spell_target", d and d.type, chat())
            assert.are.equal("Cataclysmic Blast — choose the next unit to damage", d.context.prompt)
            assert.are.equal("Cataclysmic Blast", d.context.card_name)
            assert.is_nil(d.context.order_pick)
            assert.is_true(d.context.mandatory)
            State.resolve_decision({ target_id = "a" })
        end)
        Combat.process_defeat = real_pd
        assert(ok, err)
        assert.is_nil(State.units.a, "defeated by the blast: " .. chat())
        assert.are.equal(12 - 5, State.units.b.health, chat())
        assert.are.same({ { uid = "a", killer = "nil" } }, killers)
        assert.are.same({ { uid = "a", killer = "nil" } }, defeated)
    end)

    it("CB2. a single unit in the blast: no prompt", function()
        card_unit("c", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("a", "player2", { 10, 1, 0 }, RAIDER)
        activate("c")
        State.players.player1.echo = 20
        State.players.player1.hand = { "Cataclysmic Blast" }
        Spells.play_spell("player1", "Cataclysmic Blast", { { 10, 1, 0 } })
        assert.are.equal(12 - 5, State.units.a.health, chat())
        assert.are_not.equal("action_select_spell_target", pending_type())
    end)
end)
