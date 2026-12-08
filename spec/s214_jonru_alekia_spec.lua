-- S214 (Mad Jonru stage 4): Experiment 2, Alekia (docs/dev/jonru_deck_plan.md, row 4).
--
--   Experiment 2, Alekia (Unit, Unique, 8 echo): "Transmuter: Once per activation, whenever this unit defeats an
--   enemy, you may draw a card. If you do, you may play an extra channel this activation. Arcane Precision. Flying."
--
-- Rulings (the plan's table): 7. "This unit defeats" = its attack or ability damage, never a spell (FAQ Reaper's
-- Edge). 8. The extra channel does not count against the one-channel limit; own activation only. Builder's
-- (decisions.md, 2026-12-08, stage 4): a declined draw does not use the once-per-activation up (Stone's Dominance's
-- reading); "own activation" is an activation of a unit the Transmuter's controller controls -- in an enemy's
-- activation the draw is still offered, with no extra channel; the extra channel lifts only the limit (not the
-- owner's-activation gate) and is spent by the channel that needs it; a reload at the offer loses it (class B).

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local ALEKIA = "Experiment 2, Alekia" -- ACC 2, POW 5/2, RNG 10, SPD 7, DEF 12, HP 12
local RAIDER = "Boneclaw Raider" -- DEF 12, HP 12
local HEAL = "Healing Light" -- channel, basic, 2: an ally recovers 5
local UNMAKE = "Unmake" -- channel, 5: 10 damage

local said
local real_print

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
    Legacies.reset()
    ResolutionStack.reset()
    Flow._record = nil
    Phases._move_continuation = nil
    Phases._action_mode = nil
    State.round = 2
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].hand = {}
        State.players[pk].deck = { RAIDER, RAIDER, RAIDER }
        State.players[pk].discard = {}
        State.players[pk].banish = {}
        State.players[pk].echo = 20
    end
    Combat._die_override = nil
    Combat._die_override_persist = false
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    Phases._prompt_action = function() end
    said = {}
    real_print = _G.printToAll
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
end)

after_each(function()
    _G.printToAll = real_print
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
    local r = Actions.begin_activation(uid)
    assert(r and r.valid ~= false, "activation refused: " .. tostring(r and r.reason))
end

---Answer the Transmuter offer with `key`; record each offer.
local function answer_transmuter(key)
    local offers = {}
    State._decision_auto_resolver = function(d)
        if d.type == "ability_choice" and d.context and d.context.source == "Transmuter" then
            offers[#offers + 1] = d
            return key
        end
        if d.type == "concurrent_trigger_order" then
            return d.context.options[1].value
        end
        if d.type == "concurrent_trigger_side" then
            return d.context.initiative_player
        end
        return nil
    end
    return offers
end

local function kill_by_attack(a, t)
    Combat._die_override = 19
    Combat._die_override_persist = true
    local done = false
    Actions.perform_attack(a, t, "melee", function()
        done = true
    end)
    Combat._die_override = nil
    Combat._die_override_persist = false
    return done
end

local function board(t_health)
    card_unit("al", "player1", { 0, 1, 0 }, ALEKIA)
    card_unit("t", "player2", { 1.6, 1, 0 }, RAIDER, t_health or 2)
    card_unit("t2", "player2", { -1.6, 1, 0 }, RAIDER, 2)
    card_unit("ally", "player1", { 0, 1, 4 }, RAIDER, 3)
    activate("al")
end

-- =========================================================================
describe("S214 C0 -- the card", function()
    it("C0a. Alekia is supported with its printed stats and skills; Transmuter is in SKILL_DB", function()
        local c = CARD_DB[ALEKIA]
        assert.truthy(c, "Alekia is in CARD_DB")
        assert.are.equal("unique", c.rank)
        assert.are.equal(8, c.echo_cost)
        assert.are.same({
            { name = "Transmuter", level = 1 },
            { name = "Arcane Precision", level = 1 },
            { name = "Flying", level = 1 },
        }, c.skills)
        assert.are.same({ 2, 5, 2, 10, 7, 12, 12 }, {
            c.stats.accuracy,
            c.stats.power_hit,
            c.stats.power_graze,
            c.stats.range,
            c.stats.speed,
            c.stats.defense,
            c.stats.health,
        })
        assert.truthy(SKILL_DB["Transmuter"])
    end)

    it("C0b. Arcane Precision gives Alekia Accuracy (+X, X = spells in its owner's discard), not Range", function()
        card_unit("al", "player1", { 0, 1, 0 }, ALEKIA)
        State.players.player1.discard = { HEAL, UNMAKE, RAIDER }
        assert.are.equal(4, Combat.effective_stat("al", "acc"))
        assert.are.equal(10, Combat.effective_stat("al", "rng"))
    end)
end)

-- =========================================================================
describe("S214 TM -- Transmuter", function()
    it("TM1. an attack kill offers the draw; accepted: one card drawn and the extra channel up", function()
        local offers = answer_transmuter("draw")
        board()
        assert.is_true(kill_by_attack("al", "t"), chat())
        assert.is_nil(State.units.t, "the enemy was defeated")
        assert.are.equal(1, #offers, chat())
        assert.are.equal("player1", offers[1].player_key)
        assert.are.equal(1, #State.players.player1.hand)
        assert.are.equal(2, #State.players.player1.deck)
        assert.is_true(Spells.transmuter_extra_holds("player1"))
        assert.is_false(Spells.transmuter_extra_holds("player2"))
    end)

    -- S219 (L2): the draw had no game-log line; the drawn card's name is hidden information.
    it("TM1b. the game log says the seat drew a card, and never names it", function()
        answer_transmuter("draw")
        board()
        assert.is_true(kill_by_attack("al", "t"), chat())
        local drawn = State.players.player1.hand[1]
        assert.is_string(drawn)
        local log = table.concat(GameLog.lines(40), "\n")
        assert.truthy(log:find("Transmuter: Red draws a card", 1, true), log)
        local line = nil
        for _, l in ipairs(GameLog.lines(40)) do
            if l:find("Transmuter:", 1, true) then
                line = l
            end
        end
        assert.falsy(line:find(drawn, 1, true), "the drawn card is not public: " .. line)
        assert.falsy(chat():find("player1", 1, true), "the chat names the seat: " .. chat())
    end)

    it("TM2. a spell kill offers nothing (ruling 7)", function()
        local offers = answer_transmuter("draw")
        board()
        State.players.player1.hand = { UNMAKE }
        Spells.play_spell("player1", UNMAKE, { "t" }, function() end)
        assert.is_nil(State.units.t, "the spell defeated it: " .. chat())
        assert.are.equal(0, #offers)
        assert.are.equal(3, #State.players.player1.deck)
    end)

    it("TM3. once per activation: a second kill in the same activation offers nothing", function()
        local offers = answer_transmuter("draw")
        board()
        kill_by_attack("al", "t")
        State.current_activation.ap = 2
        kill_by_attack("al", "t2")
        assert.is_nil(State.units.t2)
        assert.are.equal(1, #offers)
        assert.are.equal(1, #State.players.player1.hand)
    end)

    it("TM3b. a new activation offers it again", function()
        local offers = answer_transmuter("draw")
        board()
        kill_by_attack("al", "t")
        Actions.end_activation()
        State.units.al.exhausted = false
        activate("al")
        kill_by_attack("al", "t2")
        assert.are.equal(2, #offers, chat())
    end)

    it("TM4. declined: no card, no extra channel; the once is not used up (a later kill offers again)", function()
        local offers = answer_transmuter("decline")
        board()
        kill_by_attack("al", "t")
        assert.are.equal(0, #State.players.player1.hand)
        assert.is_false(Spells.transmuter_extra_holds("player1"))
        State.current_activation.ap = 2
        kill_by_attack("al", "t2")
        assert.are.equal(2, #offers)
    end)

    it("TM5. an empty deck: no offer", function()
        local offers = answer_transmuter("draw")
        State.players.player1.deck = {}
        board()
        kill_by_attack("al", "t")
        assert.are.equal(0, #offers)
        assert.is_false(Spells.transmuter_extra_holds("player1"))
    end)

    it("TM6. the extra channel: a second channel after the first; a third is refused", function()
        answer_transmuter("draw")
        board()
        State.players.player1.hand = { HEAL, HEAL, HEAL }
        Spells.play_spell("player1", HEAL, { "ally" }, function() end)
        assert.is_true(State.current_activation.channel_played)
        assert.is_false(Spells.can_play_spell("player1", HEAL).valid, "control: the limit holds before the kill")
        kill_by_attack("al", "t")
        assert.is_true(Spells.can_play_spell("player1", HEAL).valid)
        local r = Spells.play_spell("player1", HEAL, { "ally" }, function() end)
        assert.is_true(r == nil or r.valid ~= false, chat())
        assert.are.equal(2, #State.players.player1.discard, chat())
        assert.is_false(Spells.transmuter_extra_holds("player1"), "spent by the second channel")
        assert.is_false(Spells.can_play_spell("player1", HEAL).valid)
    end)

    it("TM6b. a channel played after the kill as the FIRST of the activation does not spend the extra", function()
        answer_transmuter("draw")
        board()
        State.players.player1.hand = { HEAL, HEAL }
        kill_by_attack("al", "t")
        Spells.play_spell("player1", HEAL, { "ally" }, function() end)
        assert.is_true(Spells.transmuter_extra_holds("player1"))
        assert.is_true(Spells.can_play_spell("player1", HEAL).valid)
    end)

    it("TM7. with Dual Spell: two channels from the hand, then the extra one", function()
        answer_transmuter("draw")
        board()
        EffectRegistry.grant_skill("al", {
            source_id = "al:test:Dual Spell",
            skill_name = "Dual Spell",
            level = 1,
            source_type = "test",
            owner = "player1",
        })
        State.players.player1.hand = { HEAL, HEAL, HEAL, HEAL }
        Spells.play_spell("player1", HEAL, { "ally" }, function() end)
        Spells.play_spell("player1", HEAL, { "ally" }, function() end)
        assert.is_false(Spells.can_play_spell("player1", HEAL).valid, "control: Dual Spell allows two")
        kill_by_attack("al", "t")
        assert.is_true(Spells.can_play_spell("player1", HEAL).valid)
        Spells.play_spell("player1", HEAL, { "ally" }, function() end)
        assert.are.equal(3, #State.players.player1.discard, chat())
        assert.is_false(Spells.can_play_spell("player1", HEAL).valid)
    end)

    it("TM8. a kill in the enemy's activation (retaliation): the draw is offered, no extra channel", function()
        local offers = answer_transmuter("draw")
        card_unit("al", "player1", { 0, 1, 0 }, ALEKIA)
        card_unit("x", "player2", { 1.6, 1, 0 }, RAIDER, 1)
        local stats = State.units.al
        stats.skills[#stats.skills + 1] = { name = "Counterattack", level = 1 }
        EffectRegistry.register_unit_skills("al")
        activate("x")
        Combat._die_override = 19
        Combat._die_override_persist = true
        Actions.perform_attack("x", "al", "melee", function() end)
        Combat._die_override = nil
        Combat._die_override_persist = false
        assert.is_nil(State.units.x, "the counterattack defeated the attacker: " .. chat())
        assert.are.equal(1, #offers, chat())
        assert.are.equal(1, #State.players.player1.hand)
        assert.is_false(Spells.transmuter_extra_holds("player1"))
        assert.is_false(offers[1].context.data.extra_channel, "the prompt offers no extra channel")
        assert.truthy(offers[1].context.text:find("no extra channel", 1, true), offers[1].context.text)
    end)

    it("TM9. the latch and the grant ride the activation record (a save keeps them)", function()
        answer_transmuter("draw")
        board()
        kill_by_attack("al", "t")
        local saved = State.serialize and State.serialize() or nil
        assert.truthy(saved)
        local act = State.current_activation
        assert.is_true(act.transmuter.al == true)
        assert.are.equal("player1", act.transmuter_channel_for)
    end)
end)

-- =========================================================================
describe("S214 BOT -- the bot", function()
    it("B1. the bot takes the Transmuter draw", function()
        local d = {
            type = "ability_choice",
            player_key = "player1",
            context = {
                source = "Transmuter",
                options = {
                    { key = "draw", label = "Draw a card" },
                    { key = "decline", label = "Decline", decline = true },
                },
                default = "decline",
            },
        }
        local list = Bot.SPECIFIC.ability_choice(d)
        assert.are.equal("draw", list[1].value)
    end)

    it("B2. after the draw the bot's castable list offers a second channel", function()
        answer_transmuter("draw")
        board()
        State.players.player1.hand = { HEAL, HEAL }
        Spells.play_spell("player1", HEAL, { "ally" }, function() end)
        assert.are.equal(0, #Bot.castable_spells("player1", "al"), "control: one spell per activation")
        kill_by_attack("al", "t")
        local names = {}
        for _, s in ipairs(Bot.castable_spells("player1", "al")) do
            names[#names + 1] = s.card_name
        end
        assert.are.same({ HEAL }, names)
    end)

    it("B3. Transmuter has a PP.SKILL_TAGS row", function()
        assert.is_not_nil(Bot._PP.SKILL_TAGS["Transmuter"])
    end)
end)

-- =========================================================================
-- Fix round (2026-12-08, two reviews of stages 3-5)
-- =========================================================================
describe("S214 FX -- fix round", function()
    it("FX1. an empty deck: the offer's own gate says so, and nothing is raised", function()
        local offers = answer_transmuter("draw")
        State.players.player1.deck = {}
        board()
        kill_by_attack("al", "t")
        assert.are.equal(0, #offers)
        assert.truthy(chat():find("deck is empty -- no card to draw", 1, true), chat())
    end)

    it("FX2. a stopped bot seat (on the roster, the loop not driving) is not offered the draw", function()
        local offers = answer_transmuter("draw")
        State.bot_players = { player1 = true }
        State.set_bot_driving(false)
        board()
        kill_by_attack("al", "t")
        assert.are.equal(0, #offers, chat())
        assert.are.equal(0, #State.players.player1.hand)
        assert.is_false(Spells.transmuter_extra_holds("player1"))
    end)

    local TWIN = "Twin Flames" -- channel, basic, 2: 2 damage to up to two enemies

    local function sums_board()
        answer_transmuter("draw")
        board()
        State.units.ally.exhausted = true -- no other own unit has a channel to give
        State.players.player1.hand = { HEAL }
        Spells.play_spell("player1", HEAL, { "ally" }, function() end)
        assert.is_true(State.current_activation.channel_played)
    end

    local function ids()
        local out = {}
        for uid in pairs(State.units) do
            out[#out + 1] = uid
        end
        table.sort(out)
        return out
    end

    it("FX3. the agent view counts Transmuter's extra channel: a second channel can finish an enemy", function()
        sums_board()
        dofile("lua/agent_view.lua")
        local AV = AgentView
        State.players.player1.hand = { TWIN }
        assert.are.equal(0, #AV.spell_sums("player1", ids(), { me = { need = 40 } }), "control: no channel left")
        kill_by_attack("al", "t")
        assert.is_true(Spells.transmuter_extra_holds("player1"), chat())
        State.players.player1.hand = { TWIN }
        local rows = AV.spell_sums("player1", ids(), { me = { need = 40 } })
        assert.are.equal(1, #rows, AV.json and AV.json(rows) or "")
        assert.are.equal(AV.code("t2"), rows[1].target)
        assert.are.equal(1, rows[1].channels)
    end)

    it("FX3b. the view's cache key moves with the extra channel", function()
        sums_board()
        dofile("lua/agent_view.lua")
        local AV = AgentView
        State.players.player1.hand = { TWIN }
        assert.are.equal(0, #(AV.spell_sums_view("player1", ids(), { me = { need = 40 } }) or {}))
        -- the grant alone (hand, echo, board unchanged)
        State.current_activation.transmuter_channel_for = "player1"
        local rows = AV.spell_sums_view("player1", ids(), { me = { need = 40 } }) or {}
        assert.is_true(#rows > 0, "a fresh answer, not the cached empty one")
    end)
end)
