-- S93 (Stage 3 M6, stage 2): the bot casts from its discard with Runefold
-- Acquisition (Polinore's legacy, Runefold Gauntlet), through the menu verb
-- { action = "legacy", legacy_name = "Runefold Acquisition" } and the seat's
-- runefold_pick prompt; the cast then walks the normal spell slot answers.
--
-- Ruling M6-S2-d: a discard spell the engine lets the seat cast now
-- (Legacies.can_play_runefold) that the bot would cast anyway (its spell
-- shape rules and a live first slot), with echo - (cost + 1) still at or above
-- the deploy reserve, only while no spell was played this activation; the
-- best tier, then the cheapest. Offered right after the hand spells, so a
-- castable hand spell (one echo cheaper) takes the activation's spell first.
-- Normal / Hard only (M6-own-2).
--
-- RULE CHECK (brief): nothing clears `_runefold_available` after a cast, and
-- that is CORRECT -- the printed text is "whenever you could normally play
-- that spell", with no per-activation cap; the normal gates bound it (see
-- spec/s93_relic_verbs_spec.lua).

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

local POLINORE = "Polinore, Prime Archivist"
local MAULER = "Cabra Mauler"
local TWIN = "Twin Flames" -- basic, 2 echo, 2 damage to up to 2 enemies
local DEAD_SPELL = "Corpse Explosion"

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
    EffectRegistry.register_unit_skills(id)
    return id
end

local function words(d)
    local out = {}
    for _, a in ipairs(Bot.decision_answers(d)) do
        local v = a.value
        if type(v) == "table" and v.action == "legacy" then
            table.insert(out, "legacy:" .. v.legacy_name)
        elseif type(v) == "table" and v.action == "spell" then
            table.insert(out, "spell:" .. v.card_name)
        elseif type(v) == "table" then
            table.insert(out, tostring(v.action))
        else
            table.insert(out, tostring(v))
        end
    end
    return out
end

local function index_of(list, w)
    for i, x in ipairs(list) do
        if x == w then
            return i
        end
    end
    return nil
end

---Polinore (player2, the bot) with Runefold Acquisition, activated through
---Actions.begin_activation so the legacy's own on_activation_start arms it.
local function seed(discard, echo)
    Legacies.register("player2", "Runefold Acquisition")
    local me = card_unit("me", "player2", { 0, 1, 0 }, POLINORE)
    card_unit("foe", "player1", { 0, 1, 8 }, MAULER)
    State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
    Engagement.update()
    local r = Actions.begin_activation(me)
    assert(r and r.valid, "activation refused")
    assert.is_true(State.current_activation._runefold_available, "fixture: the legacy armed itself")
    for _, c in ipairs(discard) do
        table.insert(State.players.player2.discard, c)
    end
    State.players.player2.echo = echo or 10
    return me
end

local function menu()
    Phases._prompt_action()
    return State.pending_decision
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
    Bot.start()
    Bot.stop()
    Bot.PACE_TICKS = 0
    Bot._answer_counts = {}
    Bot._m6_plan = nil
    Bot.set_level("player2", "normal")
    UI_Decision.hide()
    Combat._die_override = 15
    Combat._die_override_persist = true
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
    Combat._die_override = nil
    Combat._die_override_persist = false
    _tts_mock.restore()
end)

describe("S93 M6-S2-d -- the bot casts from its discard with Runefold Acquisition", function()
    it(
        "a castable damage spell in the discard: verb -> runefold_pick -> the slot -> cast, banished, cost + 1",
        function()
            seed({ TWIN }, 10)
            local d = menu()
            assert.are.equal("legacy:Runefold Acquisition", words(d)[1])
            assert.are.same({ action = "legacy", legacy_name = "Runefold Acquisition" }, Bot.choose(d))
            Bot.tick()
            local pick = State.pending_decision
            assert.are.equal("runefold_pick", pick.type)
            assert.are.same({ card_name = TWIN }, Bot.choose(pick))
            Bot.tick()
            for _ = 1, 6 do
                if State.pending_decision and State.pending_decision.type == "action_choose_action" then
                    break
                end
                Bot.tick()
            end
            -- 2 printed (+1 from Polinore's own Empower Spell).
            assert.is_true(State.units.foe.health <= State.units.foe.max_health - 2, "the damage landed")
            assert.are.equal(10 - 3, State.players.player2.echo, "normal 2 + Runefold's 1")
            assert.are.same({ TWIN }, State.players.player2.banish)
            assert.are.equal(1, Bot._answer_counts.m6_runefold)
        end
    )

    it("the echo after the cast must keep the deploy reserve", function()
        seed({ TWIN }, 4)
        State.players.player2.hand = { "Cabra Mauler" } -- reserve 4
        assert.are.equal(4, Bot.echo_reserve("player2"), "fixture: the reserve")
        assert.is_true(Legacies.can_play_runefold("player2", TWIN), "fixture: the engine would allow it")
        assert.is_nil(index_of(words(menu()), "legacy:Runefold Acquisition"))
    end)

    it("the reserve BOUNDARY: echo - (cost + 1) == reserve is offered, one echo less is not", function()
        seed({ TWIN }, 7)
        State.players.player2.hand = { "Cabra Mauler" } -- reserve 4; Twin Flames 2 + 1
        assert.are.equal(4, Bot.echo_reserve("player2"), "fixture: the reserve")
        assert.are.equal("legacy:Runefold Acquisition", words(menu())[1])
        State.players.player2.echo = 6
        assert.is_true(Legacies.can_play_runefold("player2", TWIN), "fixture: the engine would allow it")
        assert.is_nil(index_of(words(menu()), "legacy:Runefold Acquisition"))
    end)

    it("#4 Single Minded locked to a move or an attack: no Runefold (it is a spell)", function()
        seed({ TWIN }, 10)
        local act = State.current_activation
        act.single_minded = true
        assert.are.equal("legacy:Runefold Acquisition", words(menu())[1], "not yet locked: allowed")
        act.sm_choice = "move"
        assert.is_nil(index_of(words(menu()), "legacy:Runefold Acquisition"))
        act.sm_choice = "attack"
        assert.is_nil(index_of(words(menu()), "legacy:Runefold Acquisition"))
    end)

    it("a spell the bot would never cast is never Runefolded", function()
        seed({ DEAD_SPELL }, 10)
        assert.is_nil(index_of(words(menu()), "legacy:Runefold Acquisition"))
    end)

    it("no live target (a heal with nobody damaged): not offered", function()
        seed({ "Healing Light" }, 10)
        assert.is_true(Legacies.can_play_runefold("player2", "Healing Light"), "fixture: the engine would allow it")
        assert.is_nil(index_of(words(menu()), "legacy:Runefold Acquisition"))
        State.units.me.health = State.units.me.max_health - 4
        assert.are.equal("legacy:Runefold Acquisition", words(menu())[1], "and offered once someone is hurt")
    end)

    it("a castable HAND spell comes first; Runefold right after it", function()
        seed({ TWIN }, 10)
        State.players.player2.hand = { TWIN }
        local w = words(menu())
        assert.are.equal("spell:" .. TWIN, w[1])
        assert.are.equal("legacy:Runefold Acquisition", w[2])
    end)

    it("once a spell was played this activation it is not offered (the one-spell rule)", function()
        seed({ TWIN }, 10)
        State.current_activation.spell_played = true
        assert.is_nil(Bot._M6S2.runefold_pick("me", "player2"))
    end)

    it("Easy: never offered, and the picker keeps the generic decline", function()
        seed({ TWIN }, 10)
        Bot.set_level("player2", "easy")
        assert.is_nil(index_of(words(menu()), "legacy:Runefold Acquisition"))
        assert.are.equal(
            "decline",
            Bot.choose({
                type = "runefold_pick",
                player_key = "player2",
                context = { unit_id = "me", entries = { { name = TWIN, label = TWIN } } },
            })
        )
    end)

    it("a refused pick never loops: the verb is tried at this AP", function()
        seed({ TWIN }, 10)
        local d = menu()
        Bot.decision_answers(d)[1].before()
        assert.is_true(Bot.decision_answers(menu())[1].tried == true)
    end)

    -- M6 final fix round: m6_runefold counts an ACCEPTED pick only.
    it("a pick the engine REFUSES (its re-asked gate: no echo now) is not counted", function()
        seed({ TWIN }, 10)
        local d = menu()
        Bot.tick()
        local pick = State.pending_decision
        assert.are.equal("runefold_pick", pick.type)
        local ans = Bot.decision_answers(pick)[1]
        assert.are.equal("m6_runefold", ans.count_tag, "fixture: the bot picks")
        State.players.player2.echo = 0
        assert.is_true(Bot._act({ decision = pick, pk = "player2" }, ans))
        assert.are.equal("action_choose_action", State.pending_decision and State.pending_decision.type)
        assert.are.same({ TWIN }, State.players.player2.discard, "nothing was cast")
        assert.is_nil(Bot._answer_counts.m6_runefold)
        assert.are_not.equal(d, State.pending_decision)
    end)
end)
