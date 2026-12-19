-- S266 fix 1 (triage #8): Last Wail on EVERY defeat of an eligible Spirit.
--
-- Legacy text (cards.lua SKILL_DB["Last Wail"]): "Whenever a Spirit ally you own
-- is defeated, before removing it from the battlefield, you may have it perform
-- an action that costs up to 2 AP."
--
-- Before S266 the offer hung only on `on_lethal_damage` with a continuation
-- channel, so a defeat that dealt no damage (Pact of Demise, Gift of Flesh) or
-- a health write outside Combat.apply_damage (Somber Surrender's sacrifice) got
-- no Last Wail. Every unit below is its REAL CARD_DB row.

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

local MASHR = "Mashr" -- basic Human
local GREED = "Tragedy of Greed" -- basic Spirit, hp 8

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
    Legacies._last_wail_active = false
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
    Legacies._last_wail_active = false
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

---Answer every Last Wail with `answer` and end the granted action at once,
---recording what the board looked like when the offer was made.
---@param answer boolean
---@return table rec { wails = n, seen = { [unit_id] = snapshot } }
local function auto(answer)
    local rec = { wails = 0, seen = {} }
    State._decision_auto_resolver = function(d)
        if d.type == "last_wail" then
            rec.wails = rec.wails + 1
            local uid = d.context.unit_id
            local snap = {}
            for id, _ in pairs(State.units) do
                snap[id] = true
            end
            rec.seen[uid] = snap
            return { last_wail = answer }
        end
        if d.type == "action_granted_ap_choose" then
            rec.granted = (rec.granted or 0) + 1
            rec.granted_unit = State.current_activation and State.current_activation.unit_id
            return "end_granted"
        end
        return nil
    end
    return rec
end

local function defeats_of(uid)
    local n = { count = 0 }
    Events.on("on_unit_defeated", function(p)
        if p.unit_id == uid then
            n.count = n.count + 1
        end
    end, { source_id = "spec:s266:" .. uid })
    return n
end

-- Red's Mashr "rc" is the active caster far away; Red's sacrifice stands
-- engaged with Blue's Mashr "en".
local function pact_board(sacrifice_card)
    Legacies.register("player1", "Last Wail")
    card_unit("rc", "player1", { -10, 1, 0 }, MASHR)
    card_unit("sp", "player1", { 0, 1, 0 }, sacrifice_card)
    card_unit("en", "player2", { 1.6, 1, 0 }, MASHR)
    activate("rc")
    assert.is_true(Engagement.is_engaged_with("sp", "en"), "fixture: the pair must be engaged")
end

local function cast(pk, card_name, targets)
    table.insert(State.players[pk].hand, card_name)
    State.players[pk].echo = 20
    return Spells.play_spell(pk, card_name, targets)
end

describe("S266 -- Last Wail on every defeat", function()
    it("P1. Pact of Demise on a printed Spirit offers Last Wail before either unit is removed", function()
        pact_board(GREED)
        local rec = auto(true)
        local sp_defeats = defeats_of("sp")
        local m2 = State.players.player2.mastery or 0
        cast("player1", "Pact of Demise", { "sp", "en" })
        assert.are.equal(1, rec.wails, "Last Wail asked exactly once")
        assert.is_true(rec.seen.sp and rec.seen.sp.sp == true, "the spirit is still on the battlefield when asked")
        assert.is_true(rec.seen.sp and rec.seen.sp.en == true, "the enemy is not yet defeated either")
        assert.are.equal(1, rec.granted, "the spirit got its granted action")
        assert.are.equal("sp", rec.granted_unit, "the granted action ran as the spirit's sub-activation")
        assert.is_nil(State.units.sp, "the spirit is removed after its action")
        assert.is_nil(State.units.en, "the pact still takes the enemy")
        assert.are.equal(1, sp_defeats.count, "the spirit is defeated once")
        assert.are.equal(
            Combat.defeat_mastery(GREED),
            (State.players.player2.mastery or 0) - m2,
            "Blue scores the spirit exactly once"
        )
        assert.are.equal("rc", State.current_activation and State.current_activation.unit_id, "caster restored")
        assert.is_false(Legacies._last_wail_active)
    end)

    it("P2. Pact of Demise on an Umberland Lantern Spirit offers Last Wail", function()
        pact_board(MASHR)
        local ok = EffectRegistry.equip_attachment("sp", "Umberland Lantern")
        assert.is_true(ok ~= false, "fixture: the Lantern equips")
        assert.is_true(State.units.sp.spirit_type == true, "fixture: the Lantern made it a Spirit")
        local rec = auto(false)
        cast("player1", "Pact of Demise", { "sp", "en" })
        assert.are.equal(1, rec.wails, "Last Wail asked exactly once")
        assert.is_nil(State.units.sp)
        assert.is_nil(State.units.en)
    end)

    it("P3. declining leaves the pact unchanged; a non-Spirit sacrifice is never asked", function()
        pact_board(MASHR)
        local rec = auto(true)
        cast("player1", "Pact of Demise", { "sp", "en" })
        assert.are.equal(0, rec.wails, "a non-Spirit is not offered Last Wail")
        assert.is_nil(State.units.sp)
        assert.is_nil(State.units.en)
    end)

    it("S1. Somber Surrender dealing lethal damage to its own Spirit offers Last Wail once", function()
        Legacies.register("player1", "Last Wail")
        card_unit("rc", "player1", { -10, 1, 0 }, MASHR)
        card_unit("sp", "player1", { 0, 1, 0 }, GREED)
        card_unit("a2", "player1", { 3, 1, 0 }, MASHR, 1)
        activate("rc")
        local rec = auto(true)
        local sp_defeats = defeats_of("sp")
        table.insert(State.players.player1.hand, "Somber Surrender")
        State.players.player1.echo = 20
        Phases._action_spell("player1", "Somber Surrender", { "sp", "a2", State.units.sp.health })
        assert.are.equal(1, rec.wails, "Last Wail asked exactly once")
        assert.is_true(rec.seen.sp and rec.seen.sp.sp == true, "asked before the spirit is removed")
        assert.are.equal(1, rec.granted, "the spirit acted")
        assert.is_nil(State.units.sp, "then it is defeated")
        assert.are.equal(1, sp_defeats.count)
        assert.is_false(Legacies._last_wail_active)
    end)

    it("G1. Gift of Flesh on a Spirit offers Last Wail before it leaves", function()
        Legacies.register("player1", "Last Wail")
        card_unit("rc", "player1", { -10, 1, 0 }, MASHR)
        card_unit("sp", "player1", { 0, 1, 0 }, GREED)
        activate("rc")
        local rec = auto(false)
        cast("player1", "Gift of Flesh", { "sp" })
        assert.are.equal(1, rec.wails, "Last Wail asked exactly once")
        assert.is_true(rec.seen.sp and rec.seen.sp.sp == true)
        assert.is_nil(State.units.sp)
    end)

    it("A1. an ordinary attack kill is still asked exactly once (regression)", function()
        Legacies.register("player1", "Last Wail")
        card_unit("wa", "player2", { 0, 1, 0 }, MASHR)
        card_unit("sp", "player1", { 1.6, 1, 0 }, GREED, 2)
        activate("wa")
        local rec = auto(true)
        local sp_defeats = defeats_of("sp")
        local m2 = State.players.player2.mastery or 0
        local calls = 0
        Actions.perform_attack("wa", "sp", "melee", function()
            calls = calls + 1
        end)
        assert.are.equal(1, rec.wails, "Last Wail asked once, not again at the defeat")
        assert.are.equal(1, rec.granted)
        assert.is_nil(State.units.sp)
        assert.are.equal(1, sp_defeats.count)
        assert.are.equal(1, calls)
        assert.are.equal(Combat.defeat_mastery(GREED), (State.players.player2.mastery or 0) - m2)
        assert.is_false(Legacies._last_wail_active)
    end)

    it("A2. an attack kill declined is not asked a second time by the defeat", function()
        Legacies.register("player1", "Last Wail")
        card_unit("wa", "player2", { 0, 1, 0 }, MASHR)
        card_unit("sp", "player1", { 1.6, 1, 0 }, GREED, 2)
        activate("wa")
        local rec = auto(false)
        Actions.perform_attack("wa", "sp", "melee", function() end)
        assert.are.equal(1, rec.wails)
        assert.is_nil(State.units.sp)
    end)
end)
