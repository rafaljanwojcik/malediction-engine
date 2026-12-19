-- S272 item 1: Deadly Bargain's Spirit slot now offers a Spirit Seeker from her
-- Seeker zone (owner ruling 2026-12-19). The built-in bot's play must not
-- change: its plan (M7.bargain_plan) reads unit cards only, so it never names
-- the Seeker, and its slot answer for a `false` slot 3 is the decline.
-- Fixture header copied from s268_bot_bargain_spec.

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

local RAIDER = "Boneclaw Raider" -- unit, elite, 6 echo
local PENITENT = "Revalis Penitent" -- unit, elite, 5 echo, Decaying 2, no attack
local GRIZA = "Griza, Lingering Wound" -- Seeker, a Spirit, 10 echo
local DB = "Deadly Bargain"

local saved = {}

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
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
    State.units[id].rank = card.rank
    EffectRegistry.register_unit_skills(id)
    return id
end

local function activate(uid)
    State.initiative = "player2"
    State.active_player = "player2"
    State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
end

local function tick_until(pred, n)
    for _ = 1, n or 60 do
        if pred() then
            return true
        end
        Bot._cooldown = 0
        Bot.tick()
    end
    return pred()
end

local function count(list, name)
    local n = 0
    for _, c in ipairs(list or {}) do
        if c == name then
            n = n + 1
        end
    end
    return n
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
    Phases._pending_position_spell = nil
    Phases._move_continuation = nil
    Phases.reset_reprompt_bounds()
    State.current_phase = "action"
    State.round = 3
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = { player2 = true }
    State.players.player1.hand = {}
    State.players.player2.hand = {}
    State.players.player1.echo = 20
    State.players.player2.echo = 20
    State.players.player1.mastery = 15
    State.players.player2.mastery = 0
    Bot._levels = {}
    Bot.TUNE_OFF = {}
    Bot.stop()
    Bot.start()
    Bot.stop()
    Bot.PACE_TICKS = 0
    Bot.set_level("player2", "hard")
    if Bot._P then
        Bot._P.cache = nil
    end
    UI_Decision.hide()
    Combat._die_override = 15
    Combat._die_override_persist = true
    stub(_G, "printToAll", function() end)
    stub(Bridge, "show_spell_target_buttons", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
    stub(Bridge, "take_card_to_deployed_area", function(_pk, name, source, cb)
        if cb then
            cb(true, "card_" .. name:gsub("[^%w]+", "_"), source)
        end
    end)
end)

after_each(function()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    Bot.stop()
    Bot.TUNE_OFF = {}
    Bot._levels = {}
    State.bot_players = {}
    State.pending_decision = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    _tts_mock.restore()
end)

local function bargain_board()
    card_unit("me", "player2", { -14, 1, -14 }, RAIDER)
    card_unit("price", "player2", { 0, 1, 0 }, PENITENT, 1)
    card_unit("foe", "player1", { 16, 1, 16 }, RAIDER)
    State.players.player2.hand = { DB }
    State.players.player2.seeker_card = GRIZA
    activate("me")
end

local function bargain_plan()
    for _, s in ipairs(Bot.castable_spells("player2", "me")) do
        if s.card_name == DB then
            return s.seeker_plan
        end
    end
    return nil
end

describe("S272 -- the bot's Deadly Bargain never plays the Seeker from her zone", function()
    it("K1. fixture: the engine slot WOULD offer Griza to this seat", function()
        bargain_board()
        local slot3 = Spells.DEFINITIONS[DB].target_slots[3]
        assert.is_true(slot3.include_seeker == true)
        assert.is_true(Bridge.seeker_in_zone("player2", GRIZA))
        assert.is_true(slot3.card_filter(CARD_DB[GRIZA], GRIZA, {}, nil, "player2"))
    end)

    it("K2. the plan still names no Spirit (slot 3 declined)", function()
        bargain_board()
        local plan = bargain_plan()
        assert.is_not_nil(plan, "fixture: the doomed Penitent clears the bar alone")
        assert.are.equal(false, plan.cards[3])
    end)

    it("K3. through the seat's door: the cast resolves and Griza stays in her zone", function()
        bargain_board()
        Phases._prompt_action()
        assert.is_true(tick_until(function()
            return count(State.players.player2.discard, DB) == 1
        end))
        for _, u in pairs(State.units) do
            assert.are_not.equal(GRIZA, u.card_name, "Griza is not deployed")
        end
        assert.are.equal(18, State.players.player2.echo, "only the spell was paid")
    end)
end)
