-- S273: a Counterattack / Riposte answering a Spirit Master attack damages the
-- Spirit -- and the one recorded case of 0 damage is Guardian's Aegis.
--
-- July 2026 FAQ p31, SPIRIT MASTER: a Counterattack / Riposte retaliates against
-- "The spirit who performed the attack". Griza run 4, l4p s5 R5 (trail L113-L114):
-- Griza (M1) used Spirit Master through Epher, the Setting Sun (M6) on a
-- Spellbound Gargoyle carrying Vengeance and Retribution (Counterattack +
-- Riposte). Epher hit for 5 (the Gargoyle 8 -> 3, survives), the Gargoyle
-- retaliated -- "graze, rolled damage 1" -- and Epher stayed 16/16. Epher's own
-- skills (Reach 3, Sweep), the Gargoyle's and Griza's prevent nothing, but Red's
-- Tragedy of Greed stood within 1" of Epher carrying Guardian's Aegis
-- ("Resistance 1 skill is active for this unit and all nearby allies."): 1 - 1 = 0.
-- Working as designed; the first test shows the damage lands without it.
--
-- Every unit and item is a REAL CARD_DB row; the attack goes through the real
-- skill door (APSkills.use_skill).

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

local GRIZA = "Griza, Lingering Wound"
local EPHER = "Epher, the Setting Sun" -- a Spirit: Reach 3, Sweep; DEF 13, HP 16
local GARGOYLE = "Spellbound Gargoyle" -- Flying, Nimble; ACC 1, DEF 12, HP 8, POW 3/1
local RELIC = "Vengeance and Retribution" -- relic: Counterattack, Riposte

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

local real_print
local said
before_each(function()
    _tts_mock.snapshot()
    reset_all()
    real_print = _G.printToAll
    said = {}
    _G.printToAll = function(msg)
        table.insert(said, tostring(msg))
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

local function activate(uid)
    State.activation_order = {
        last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = State.units[uid].owner
    Engagement.update()
    Actions.begin_activation(uid)
end

---Griza M, Epher P beside her, the relic-carrying Gargoyle A in Epher's melee.
local function board(gargoyle_hp)
    card_unit("M", "player1", { 0, 1, 0 }, GRIZA)
    card_unit("P", "player1", { 3, 1, 0 }, EPHER)
    card_unit("A", "player2", { 4.6, 1, 0 }, GARGOYLE, gargoyle_hp)
    local ok, why = EffectRegistry.equip_attachment("A", RELIC, nil, { reason = "transfer" })
    assert.is_true(ok and true or false, "fixture: equip the relic: " .. tostring(why))
    assert.are.equal(1, EffectRegistry.has_skill("A", "Counterattack"), "fixture: the relic grants Counterattack")
    assert.are.equal(1, EffectRegistry.has_skill("A", "Riposte"), "fixture: and Riposte")
    activate("M")
    assert.is_true(APSkills.spirit_master_pair_check("M", "P", "A").valid, "fixture: Epher can attack A for Griza")
end

describe("S273 Spirit Master: the retaliation lands on the Spirit", function()
    it("a graze Counterattack after a Spirit Master hit damages the Spirit (l4p s5)", function()
        board()
        -- d20 10 both times, as in the record: Epher (Griza's ACC 4) 14 vs DEF 12
        -- -> hit; the Gargoyle's retaliation (ACC 1) 11 vs Epher's DEF -> graze.
        Combat._die_override = 10
        Combat._die_override_persist = true
        local retaliations = {}
        Events.on("on_retaliation_resolved", function(d)
            retaliations[#retaliations + 1] = d
        end, { source_id = "s273_ret_spy" })
        local res = nil
        APSkills.use_skill("M", "Spirit Master", { "P", "A" }, function(r)
            res = r
        end)

        assert.is_not_nil(res, "the skill completes")
        assert.are.equal(3, State.units.A.health, "fixture: Griza's POW 5 hit, the Gargoyle survives at 3")
        assert.are.equal(1, #retaliations, "fixture: the Gargoyle retaliated once")
        assert.are.equal(15, State.units.P.health, "the Gargoyle's graze (POW 1) is dealt to Epher")
        assert.are.equal(14, State.units.M.health, "and not to Griza")
    end)

    it("the record's 0: Guardian's Aegis on a nearby ally gives Epher Resistance 1 (working as designed)", function()
        -- The l4p s5 board: Red's M2, Tragedy of Greed, carried Guardian's Aegis
        -- ("Resistance 1 skill is active for this unit and all nearby allies.";
        -- Shield Wall 2) within 1" of Epher -- the trail's own STATS line reads
        -- "def15 ... def +2: Shield Wall of M2 (within 1")", which is the 15 the
        -- retaliation rolled against. The graze's 1 damage, less Resistance 1,
        -- is 0.
        board()
        card_unit("T", "player1", { 3, 1, -1.6 }, "Tragedy of Greed")
        local ok, why = EffectRegistry.equip_attachment("T", "Guardian's Aegis", nil, { reason = "transfer" })
        assert.is_true(ok and true or false, "fixture: equip Guardian's Aegis: " .. tostring(why))
        assert.is_true(Movement.is_within("T", "P", 1), "fixture: Epher is nearby the Aegis bearer")
        Combat._die_override = 10
        Combat._die_override_persist = true
        local retaliations = 0
        Events.on("on_retaliation_resolved", function()
            retaliations = retaliations + 1
        end, { source_id = "s273_ret_spy2" })

        APSkills.use_skill("M", "Spirit Master", { "P", "A" }, function() end)

        assert.are.equal(3, State.units.A.health, "fixture: the hit lands, the Gargoyle survives")
        assert.are.equal(1, retaliations, "fixture: the Gargoyle retaliated")
        assert.are.equal(16, State.units.P.health, "graze 1 - Resistance 1 = 0: Epher stays 16, as recorded")
    end)
end)
