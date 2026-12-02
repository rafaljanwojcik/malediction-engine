-- S155: Runefold Acquisition and Dual Spell, the one-channel limit (Polinore).
--
-- Dual Spell: "During this unit's activation, if you played a channel from your
-- hand you may play a second one from your hand." Runefold Acquisition: "You may
-- play basic or elite spells from your discard pile by spending 1 extra echo
-- (whenever you could normally play that spell)". Rulebook p14: one Channel per
-- activation. July 2026 FAQ, RUNEFOLD GAUNTLET: "During Polinore's activation,
-- can I cast a channel from my hand and then a channel from my discard pile?
-- A: No."
--
-- The defect (a recorded game): Runefold stages the discard card in the HAND for
-- the cast, so `channels_played_from_hand` counted the discard channel, and Dual
-- Spell then let a hand channel follow it (`runefold Twin Flames`, then Liastrum
-- Discharge from hand). And the FAQ's own sequence (hand, then discard) was let
-- through by the same branch: one channel from hand satisfied Dual Spell's
-- condition, and the Runefold cast was taken as the "second one from your hand".
--
-- Every example drives the real doors (Spells.play_spell for the hand cast,
-- Legacies.play_runefold_spell for the discard cast) and reads the verdict where
-- the seat and the bot read it: Spells.can_play_spell (the hand drop / menu
-- gate), Legacies.can_play_runefold + Legacies.get_available_actions (the
-- Runefold HUD button and picker), and Bot.castable_spells (the bot's menu).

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
require("effects.active_relics")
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

local POLINORE = "Polinore, Prime Archivist" -- Dual Spell, Empower Spell
local MAULER = "Cabra Mauler"
local TWIN = "Twin Flames" -- basic channel, 2 echo
local DISCHARGE = "Liastrum Discharge" -- basic channel, 3 echo

local saved = {}

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function card_unit(id, owner, pos, card_name)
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
        max_health = 40,
        health = 40,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

---Polinore (player2) with Runefold Acquisition, activated through
---Actions.begin_activation so the legacy's own on_activation_start arms it.
local function seed(hand, discard)
    Legacies.register("player2", "Runefold Acquisition")
    local me = card_unit("me", "player2", { 0, 1, 0 }, POLINORE)
    card_unit("foe", "player1", { 0, 1, 6 }, MAULER)
    State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
    Engagement.update()
    local r = Actions.begin_activation(me)
    assert(r and r.valid, "activation refused")
    assert.is_true(State.current_activation._runefold_available, "fixture: the legacy armed itself")
    assert.is_truthy(EffectRegistry.has_skill(me, "Dual Spell"), "fixture: Polinore carries Dual Spell")
    State.players.player2.hand = {}
    for _, c in ipairs(hand) do
        table.insert(State.players.player2.hand, c)
    end
    for _, c in ipairs(discard) do
        table.insert(State.players.player2.discard, c)
    end
    State.players.player2.echo = 30
    return me
end

local function cast_from_hand(name)
    local res = Spells.play_spell("player2", name, { "foe" })
    assert.is_truthy(res, "the hand cast stayed synchronous")
    assert.is_true(res.valid, "fixture: the hand cast " .. name .. " is legal: " .. tostring(res.reason))
end

local function cast_from_discard(name)
    local res = Legacies.play_runefold_spell("player2", name, { "foe" })
    assert.is_truthy(res, "the Runefold cast stayed synchronous")
    assert.is_true(res.valid, "fixture: the Runefold cast " .. name .. " is legal: " .. tostring(res.reason))
end

local function runefold_button(uid)
    for _, b in ipairs(Legacies.get_available_actions(uid)) do
        if b.button_id == "runefold" then
            return b
        end
    end
    return nil
end

local function bot_offers(uid, name)
    for _, row in ipairs(Bot.castable_spells("player2", uid)) do
        if row.card_name == name then
            return true
        end
    end
    return false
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
    State.current_phase = "action"
    State.initiative = "player2"
    State.active_player = "player2"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = { player2 = true }
    State.players.player1.hand = {}
    State.players.player2.hand = {}
    State.players.player1.echo = 0
    Bot.stop()
    Bot.PACE_TICKS = 0
    Bot.set_level("player2", "hard")
    stub(_G, "printToAll", function() end)
    stub(Bridge, "show_spell_target_buttons", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
    stub(Bridge, "move_card_from_discard_to_banish", function()
        return true
    end)
end)

after_each(function()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    Bot.stop()
    Bot.set_level("player2", "normal")
    State.bot_players = {}
    State.pending_decision = nil
    _tts_mock.restore()
end)

describe("S155 -- a Runefold channel and Dual Spell share the one-channel limit", function()
    it("a Runefold channel first: no hand channel after it (the recorded game)", function()
        local me = seed({ DISCHARGE }, { TWIN })
        assert.is_true(Spells.can_play_spell("player2", DISCHARGE).valid, "fixture: castable before anything")
        cast_from_discard(TWIN)
        assert.are.same({ TWIN }, State.players.player2.banish, "fixture: the Runefold cast resolved")

        local check = Spells.can_play_spell("player2", DISCHARGE)
        assert.is_false(check.valid, "a discard channel does not satisfy Dual Spell's 'from your hand'")
        assert.are.equal("already played a channel this activation", check.reason)
        assert.is_false(bot_offers(me, DISCHARGE), "and the bot's menu does not offer it")
    end)

    it("a Runefold channel first: no second Runefold channel either", function()
        local me = seed({}, { TWIN, DISCHARGE })
        cast_from_discard(TWIN)
        local ok = Legacies.can_play_runefold("player2", DISCHARGE)
        assert.is_false(ok, "one channel per activation, Dual Spell or not")
        assert.is_nil(runefold_button(me), "the Runefold HUD button is gone")
    end)

    it("a hand channel first: no Runefold channel after it (FAQ, RUNEFOLD GAUNTLET)", function()
        local me = seed({ TWIN }, { DISCHARGE })
        assert.is_true(Legacies.can_play_runefold("player2", DISCHARGE), "fixture: castable before anything")
        cast_from_hand(TWIN)
        local ok, reason = Legacies.can_play_runefold("player2", DISCHARGE)
        assert.is_false(ok, "the FAQ: hand, then discard is a No")
        assert.are.equal("already played a channel this activation", reason)
        assert.is_nil(runefold_button(me), "the Runefold HUD button is gone")
        local res = Legacies.play_runefold_spell("player2", DISCHARGE, { "foe" })
        assert.is_false(res.valid, "and the door itself refuses")
        assert.are.same(
            { DISCHARGE, TWIN },
            State.players.player2.discard,
            "nothing moved (Twin Flames: the hand cast)"
        )
        assert.are.same({}, State.players.player2.banish)
    end)

    it("a hand channel, then a second HAND channel: Dual Spell still allows it", function()
        local me = seed({ TWIN, DISCHARGE }, {})
        cast_from_hand(TWIN)
        assert.is_true(Spells.can_play_spell("player2", DISCHARGE).valid, "Dual Spell's second channel")
        assert.is_true(bot_offers(me, DISCHARGE), "and the bot's menu offers it")
        cast_from_hand(DISCHARGE)
        State.players.player2.hand = { TWIN }
        local check = Spells.can_play_spell("player2", TWIN)
        assert.is_false(check.valid, "no third")
    end)

    it("the discard marker never outlives the cast it was set for", function()
        seed({ DISCHARGE }, { TWIN })
        cast_from_discard(TWIN)
        assert.is_nil(State.current_activation._cast_from_discard, "consumed by the cast")
        local ok = Legacies.can_play_runefold("player2", TWIN)
        assert.is_false(ok)
        assert.is_nil(State.current_activation._cast_from_discard, "and the probe puts it back")
    end)
end)
