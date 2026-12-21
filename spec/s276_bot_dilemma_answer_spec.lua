-- S276 (owner ruling 2026-12-21): the bot's answer to Dilemma of Fate cast against it.
--
-- Dilemma of Fate: "An opponent chooses an effect for you to resolve: - Choose an ally. It recovers 8 health.
-- - Choose up to two enemies. Deal 4 damage to each of them."
--
-- Ruling: Normal and Hard pick the option that helps the caster LESS; Easy keeps today's answer (the first
-- option, the heal). The rule (Bot.dilemma_worth):
--   heal   = the most the caster can recover on one of its units: min(8, missing health), plus that unit's kill
--            value (and the king bonus for a Seeker or relic carrier) when it is about to be lost otherwise (an
--            engaged bot unit's printed hit reaches its health);
--   damage = the best two of the bot's own units: min(health, 4 after its reductions), plus the unit's kill value
--            (and the king bonus) when the 4 defeats it.
-- Damage only when it is worth strictly less than the heal; a tie goes to the heal. Only a cast by a seat that is
-- not a bot (a human, an agent) is answered this way: a bot's own Dilemma against a bot is answered as before.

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
require("flow")
require("test_harness")
require("main")
require("bot")

local PRISTINE_EVENTS = Events.snapshot()

local RAIDER = "Boneclaw Raider" -- 12 health, POW 4/2
local DILEMMA = "Dilemma of Fate"

local saved = {}
local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function card_unit(id, owner, pos, health, skills, card_name, attachments)
    local card = CARD_DB[card_name or RAIDER]
    assert(card, "fixture drift: no CARD_DB row for " .. tostring(card_name))
    local stats = Bridge._map_card_stats(card)
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = card_name or RAIDER,
        position = pos,
        stats = stats,
        skills = skills or {},
        attachments = attachments or {},
        max_health = stats.hp,
        health = health or stats.hp,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

---The human (player1) casts Dilemma of Fate through the seat's door; returns the bot's mode prompt.
local function cast_dilemma()
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
    Engagement.update()
    assert(Actions.begin_activation("caster").valid)
    State.players.player1.hand = { DILEMMA }
    Phases._prompt_action()
    State.resolve_decision({ action = "spell", card_name = DILEMMA })
    local mode = State.pending_decision
    assert.are.equal("action_select_spell_slot_mode", mode.type)
    assert.are.equal("player2", mode.player_key)
    return mode
end

before_each(function()
    _tts_mock.snapshot()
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
    Phases._action_mode = nil
    Phases._deferred_walks = {}
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = { player2 = true }
    State.players.player1.echo = 10
    State.players.player2.echo = 10
    State.players.player2.hand = {}
    Bot.stop()
    Bot.start()
    Bot.stop()
    Bot.PACE_TICKS = 0
    Bot.set_level("player2", "normal")
    UI_Decision.hide()
    stub(_G, "printToAll", function() end)
    stub(Bridge, "show_spell_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
    card_unit("caster", "player1", { -10, 1, -10 })
end)

after_each(function()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    Bot.set_level("player2", nil)
    Bot.stop()
    State.bot_players = {}
    State.remote_players = {}
    State.pending_decision = nil
    Phases._deferred_walks = {}
    _tts_mock.restore()
end)

describe("S276 the bot's answer to Dilemma of Fate (owner ruling 2026-12-21)", function()
    it("Normal: the heal is worth 8, one bot unit takes only 4 -> damage", function()
        card_unit("ally", "player1", { -8, 1, -10 }, 3) -- missing 9: the heal is worth 8
        card_unit("b1", "player2", { 12, 1, 12 })
        local mode = cast_dilemma()
        assert.are.same({ card_name = "damage" }, Bot.choose(mode))
    end)

    it("Normal: a tie (8 healed against 4 + 4 dealt) goes to the heal", function()
        card_unit("ally", "player1", { -8, 1, -10 }, 3)
        card_unit("b1", "player2", { 12, 1, 12 })
        card_unit("b2", "player2", { 14, 1, 12 })
        local mode = cast_dilemma()
        assert.are.same({ card_name = "heal" }, Bot.choose(mode))
    end)

    it("Normal: nothing of the caster's to heal -> the heal (it helps nobody)", function()
        card_unit("b1", "player2", { 12, 1, 12 })
        local mode = cast_dilemma()
        assert.are.same({ card_name = "heal" }, Bot.choose(mode))
    end)

    it("Normal: the 4 would defeat a bot unit -> the heal", function()
        card_unit("ally", "player1", { -8, 1, -10 }, 3)
        card_unit("b1", "player2", { 12, 1, 12 }, 4)
        local mode = cast_dilemma()
        assert.are.same({ card_name = "heal" }, Bot.choose(mode))
    end)

    it("Normal: the bot's reductions count (Resistance 2: 2 + 2 dealt against 5 healed) -> damage", function()
        card_unit("ally", "player1", { -8, 1, -10 }, 7) -- missing 5
        card_unit("b1", "player2", { 12, 1, 12 }, nil, { { name = "Resistance", level = 2 } })
        card_unit("b2", "player2", { 14, 1, 12 }, nil, { { name = "Resistance", level = 2 } })
        local mode = cast_dilemma()
        assert.are.same({ card_name = "damage" }, Bot.choose(mode))
    end)

    it("Normal: a caster's unit about to be lost (engaged, one hit from death) makes the heal worth more", function()
        -- ally at 4 health, engaged with b1 (POW 4): healed it lives; the 4 + 4 below defeats nothing.
        card_unit("ally", "player1", { 0, 1, 0 }, 4)
        card_unit("b1", "player2", { 1.6, 1, 0 })
        card_unit("b2", "player2", { 14, 1, 12 })
        local mode = cast_dilemma()
        assert.is_true(Engagement.is_engaged == nil or Engagement.is_engaged("ally"), "PRECONDITION: engaged")
        assert.are.same({ card_name = "damage" }, Bot.choose(mode))
    end)

    it("Hard answers as Normal", function()
        Bot.set_level("player2", "hard")
        card_unit("ally", "player1", { -8, 1, -10 }, 3)
        card_unit("b1", "player2", { 12, 1, 12 })
        local mode = cast_dilemma()
        assert.are.same({ card_name = "damage" }, Bot.choose(mode))
    end)

    it("Easy keeps today's answer: the first option", function()
        Bot.set_level("player2", "easy")
        card_unit("ally", "player1", { -8, 1, -10 }, 3)
        card_unit("b1", "player2", { 12, 1, 12 })
        local mode = cast_dilemma()
        assert.are.same({ card_name = "heal" }, Bot.choose(mode))
    end)

    it("a bot's own Dilemma against a bot is answered as before (the first option)", function()
        State.bot_players = { player1 = true, player2 = true }
        card_unit("ally", "player1", { -8, 1, -10 }, 3)
        card_unit("b1", "player2", { 12, 1, 12 })
        local mode = cast_dilemma()
        assert.are.same({ card_name = "heal" }, Bot.choose(mode))
    end)

    it("B-1: an AGENT's Dilemma (a remote seat on the bot roster) is weighed like a human's", function()
        State.bot_players = { player1 = true, player2 = true }
        State.remote_players = { player1 = true }
        card_unit("ally", "player1", { -8, 1, -10 }, 3)
        card_unit("b1", "player2", { 12, 1, 12 })
        local mode = cast_dilemma()
        assert.are.same({ card_name = "damage" }, Bot.choose(mode))
    end)

    describe("B-8: the worths' king bonus, exhausted threats, Spell Immunity", function()
        local SEEKER = "Thundersteps"

        it("damage arm: a relic carrier the 4 defeats weighs the king bonus once (kill_value has none)", function()
            card_unit("c1", "player2", { 12, 1, 12 }, 4, nil, nil, { "Ring of Time" })
            local kv = Bot.kill_value("c1", "player1")
            assert.is_true(kv < Bot.KILL_WIN_BONUS, "PRECONDITION: no winning-kill bonus in the kill value")
            assert.are.equal(4 + kv + Bot.KILL_WIN_BONUS, Bot.dilemma_worth("player2").damage)
        end)

        it("damage arm: when kill_value already holds the winning-kill bonus, the king adds nothing more", function()
            card_unit("c1", "player2", { 12, 1, 12 }, 4, nil, nil, { "Ring of Time" })
            State.players.player1.mastery = 45
            State.players.player2.mastery = 0
            local kv = Bot.kill_value("c1", "player1")
            assert.is_true(kv >= Bot.KILL_WIN_BONUS, "PRECONDITION: the kill wins, the bonus is in the kill value")
            assert.are.equal(4 + kv, Bot.dilemma_worth("player2").damage)
        end)

        it("damage arm: the bot's Seeker the 4 defeats is a king", function()
            card_unit("s1", "player2", { 12, 1, 12 }, 4, nil, SEEKER)
            local kv = Bot.kill_value("s1", "player1")
            assert.is_true(kv < Bot.KILL_WIN_BONUS)
            assert.are.equal(4 + kv + Bot.KILL_WIN_BONUS, Bot.dilemma_worth("player2").damage)
        end)

        it("heal arm: the caster's Seeker about to be lost weighs its kill value and the king bonus", function()
            card_unit("s1", "player1", { 0, 1, 0 }, 4, nil, SEEKER)
            card_unit("b1", "player2", { 1.6, 1, 0 })
            Engagement.update()
            local hp_missing = State.units.s1.max_health - 4
            local kv = Bot.kill_value("s1", "player2")
            assert.are.equal(math.min(8, hp_missing) + kv + Bot.KILL_WIN_BONUS, Bot.dilemma_worth("player2").heal)
        end)

        it("an EXHAUSTED engaged bot unit threatens nothing: the heal is worth its health only", function()
            card_unit("ally", "player1", { 0, 1, 0 }, 4)
            card_unit("b1", "player2", { 1.6, 1, 0 })
            State.units.b1.exhausted = true
            Engagement.update()
            assert.are.equal(8, Bot.dilemma_worth("player2").heal)
        end)

        it("Spell Immunity: the bot's owner ignores the spell (M5.spell_immunity), so its 4 counts 0", function()
            local SI = { { name = "Spell Immunity", level = 1 } }
            card_unit("b1", "player2", { 12, 1, 12 }, 4, SI)
            card_unit("b2", "player2", { 14, 1, 12 }, nil, SI)
            assert.are.equal(0, Bot.dilemma_worth("player2").damage)
        end)
    end)

    it("the worths, as documented", function()
        card_unit("ally", "player1", { -8, 1, -10 }, 3)
        card_unit("b1", "player2", { 12, 1, 12 })
        card_unit("b2", "player2", { 14, 1, 12 }, 2)
        local w = Bot.dilemma_worth("player2")
        assert.are.equal(8, w.heal)
        assert.is_true(w.damage > 4 + 2, "b2's defeat weighs more than its 2 health: " .. tostring(w.damage))
    end)
end)
