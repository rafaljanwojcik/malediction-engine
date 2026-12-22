-- S279 (faults7 triage, group 3): two engine CHAT LINES that told the reader something false. Words only: what the
-- engine does is unchanged, and each test also pins the behaviour the line describes.
--
--   RV  Reversion (card: "As a spell is played, cancel it before resolving its effects. Instead of placing that spell
--       in the discard pile, return it to its owner's hand at the end of the activation."). The cancel line said "the
--       card and its echo are spent" for a card that comes back, and the return itself printed nothing (faults7 #13,
--       Londriel b1i s6 #85, s7 #52).
--   RS  Rush of Salvation: "X absorbs 4 damage for Griza" printed the figure BEFORE the absorber's own reductions;
--       the absorber's Resistance then took 1 (game_rules.md "If absorber has Resistance, it reduces absorbed
--       damage"; faults7 #27, Griza n6p s5 #111). Three print sites: Actions.perform_attack,
--       Actions.apply_attack_damage and effects/spells.lua's spell attacks (Rebounding Throw, Trial of Stone). The
--       line keeps its "absorbs N damage for <card> (" head: scripts/agent_bridge/core.py ABSORB_FOR reads it.
--
-- Every fixture unit is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local RAIDER = "Boneclaw Raider" -- ACC 2, POW 4/2, DEF 12, HP 12, RNG 0
local THROW = "Rebounding Throw"
local BOOTS = "Scout's Boots"
local RUSH = "Rush of Salvation"
local FILLER = "Valorous Command"
local REDUCTIONS = "(Rush of Salvation; the figure before its own reductions, such as Resistance)"

local said
local real_print
local real_roll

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
    Flow._record = nil
    State.round = 2
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.players.player1.deck = { FILLER, FILLER, FILLER }
    State.players.player2.deck = { FILLER, FILLER, FILLER }
    Combat._die_override = nil
    Combat._die_override_persist = false
    Phases._prompt_action = function() end
    said = {}
    real_print = _G.printToAll
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
    real_roll = Combat.roll_die
end)

after_each(function()
    Combat.roll_die = real_roll
    _G.printToAll = real_print
    State.set_bot_driving(false)
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.pending_decision = nil
    State._decision_queue = {}
    State.bot_players = {}
    Flow._record = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function chat()
    return table.concat(said, "\n")
end

local function lines_with(needle)
    local out = {}
    for _, l in ipairs(said) do
        if string.find(l, needle, 1, true) then
            out[#out + 1] = l
        end
    end
    return out
end

local function card_unit(id, owner, pos, card_name, extra_skills)
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
    end
    for _, s in ipairs(extra_skills or {}) do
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
        health = stats.hp,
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
    local r = Actions.begin_activation(uid)
    assert(r and r.valid ~= false, "activation refused: " .. tostring(r and r.reason))
end

local function dice(list)
    local i = 0
    Combat.roll_die = function(pk, cb, ctx)
        i = i + 1
        Combat._die_override = list[i] or list[#list]
        Combat._die_override_persist = false
        return real_roll(pk, cb, ctx)
    end
end

local function drive(answer, limit)
    for _ = 1, limit or 40 do
        local pd = State.pending_decision
        if not pd then
            break
        end
        State.resolve_decision(answer(pd))
    end
end

local function window_of(pd)
    return pd.type == "swift_reaction" and pd.context and pd.context.window_type or nil
end

local function count(list, name)
    local k = 0
    for _, v in ipairs(list) do
        if v == name then
            k = k + 1
        end
    end
    return k
end

-- =========================================================================
-- RV. Reversion
-- =========================================================================

describe("S279 RV -- the Reversion cancel says the card comes back, and its return is printed", function()
    local function board(counter)
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("d", "player2", { 4, 1, 0 }, RAIDER)
        State.players.player1.echo = 10
        State.players.player2.echo = 10
        State.players.player1.hand = { "Twin Flames" }
        State.players.player2.hand = { counter }
        activate("x")
        Spells.play_spell("player1", "Twin Flames", { "d" }, function() end)
        drive(function(pd)
            if window_of(pd) == "spell_play" and pd.player_key == "player2" then
                return { card_name = counter }
            end
            return nil
        end)
    end

    it("RV1. a Reversion cancel names the return, never 'the card and its echo are spent'", function()
        board("Reversion")
        local s = chat()
        assert.are.equal(12, State.units.d.health, "PRECONDITION: Twin Flames was cancelled: " .. s)
        local cancel = lines_with("Twin Flames is cancelled -- it does not resolve (")
        assert.are.equal(1, #cancel, s)
        assert.is_nil(cancel[1]:find("the card and its echo are spent", 1, true), cancel[1])
        assert.is_truthy(
            cancel[1]:find(
                "its echo is spent; Reversion returns the card to Red's hand at the end of this activation",
                1,
                true
            ),
            cancel[1]
        )
    end)

    it("RV2. the card goes back to hand at the activation's end, and a line says so", function()
        board("Reversion")
        assert.are.equal(0, #lines_with("(Reversion)"), "nothing returned yet: " .. chat())
        Actions.end_activation()
        local s = chat()
        assert.are.equal(1, count(State.players.player1.hand, "Twin Flames"), s)
        assert.are.equal(0, count(State.players.player1.discard, "Twin Flames"), s)
        assert.are.equal(1, #lines_with("Twin Flames returns to Red's hand (Reversion)"), s)
    end)

    it("RV3. control: a plain counter (Runefold Ward) keeps 'the card and its echo are spent'", function()
        board("Runefold Ward")
        local s = chat()
        assert.are.equal(12, State.units.d.health, "PRECONDITION: Twin Flames was cancelled: " .. s)
        assert.are.equal(
            1,
            #lines_with("Twin Flames is cancelled -- it does not resolve (the card and its echo are spent)."),
            s
        )
        Actions.end_activation()
        assert.are.equal(0, #lines_with("(Reversion)"), chat())
        assert.are.equal(0, count(State.players.player1.hand, "Twin Flames"), chat())
    end)
end)

-- =========================================================================
-- RS. Rush of Salvation
-- =========================================================================

describe("S279 RS -- the Rush of Salvation absorb line says its figure is before the absorber's reductions", function()
    local RESIST = { { name = "Resistance", level = 1 } }

    local function rush_answer(dest)
        return function(pd)
            if window_of(pd) == "attack_declared" then
                return { card_name = RUSH, targets = { "ab", dest } }
            end
            return nil
        end
    end

    it("RS1. a melee attack (Actions.perform_attack): the absorber's Resistance 1 takes 1 of the 6", function()
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("d", "player2", { 1.6, 1, 0 }, RAIDER)
        card_unit("ab", "player2", { 6, 1, 0 }, RAIDER, RESIST)
        State.players.player2.hand = { RUSH }
        State.players.player2.echo = 10
        activate("x")
        dice({ 20 })
        local done = false
        Actions.perform_attack("x", "d", "melee", function()
            done = true
        end)
        drive(rush_answer({ 3.2, 1, 0 }))
        local s = chat()
        assert.is_true(done, s)
        assert.are.equal(12, State.units.d.health, s)
        local lost = 12 - State.units.ab.health
        assert.is_true(lost > 0, s)
        local line = lines_with("(Rush of Salvation")
        assert.are.equal(1, #line, s)
        assert.is_truthy(line[1]:find("absorbs " .. (lost + 1) .. " damage for " .. RAIDER .. " (", 1, true), s)
        assert.is_truthy(line[1]:find(REDUCTIONS, 1, true), line[1])
    end)

    it("RS2. a spell attack (Rebounding Throw, effects/spells.lua): the same words", function()
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("d", "player2", { 4, 1, 0 }, RAIDER)
        card_unit("ab", "player2", { 9, 1, 0 }, RAIDER, RESIST)
        assert.is_true(EffectRegistry.equip_attachment("x", BOOTS, nil, { reason = "transfer" }) and true or false)
        State.players.player1.echo = 10
        State.players.player2.echo = 10
        State.players.player1.hand = { THROW }
        State.players.player2.hand = { RUSH }
        activate("x")
        dice({ 19 })
        Spells.play_spell("player1", THROW, { "x", "d", BOOTS }, function() end)
        drive(rush_answer({ 5.6, 1, 0 }))
        local s = chat()
        assert.are.equal(12, State.units.d.health, s)
        assert.are.equal(12 - 5, State.units.ab.health, "a hit 4 + 2, Resistance 1: " .. s)
        local line = lines_with("(Rush of Salvation")
        assert.are.equal(1, #line, s)
        assert.is_truthy(line[1]:find("absorbs 6 damage for " .. RAIDER .. " (", 1, true), s)
        assert.is_truthy(line[1]:find(REDUCTIONS, 1, true), line[1])
    end)

    it("RS3. Actions.apply_attack_damage (an attack outside perform_attack): the same words", function()
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("d", "player2", { 1.6, 1, 0 }, RAIDER)
        card_unit("ab", "player2", { 3.2, 1, 0 }, RAIDER, RESIST)
        local done = false
        Actions.apply_attack_damage(
            "x",
            "d",
            "ab",
            { damage = 4, result_type = "hit" },
            { source = "attack", source_unit_id = "x", source_context = { attack_result = "hit" } },
            function()
                done = true
            end
        )
        local s = chat()
        assert.is_true(done, s)
        assert.are.equal(12, State.units.d.health, s)
        assert.are.equal(12 - 3, State.units.ab.health, "4 - Resistance 1: " .. s)
        local line = lines_with("(Rush of Salvation")
        assert.are.equal(1, #line, s)
        assert.is_truthy(line[1]:find("absorbs 4 damage for " .. RAIDER .. " (", 1, true), s)
        assert.is_truthy(line[1]:find(REDUCTIONS, 1, true), line[1])
    end)
end)
