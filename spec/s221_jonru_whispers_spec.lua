-- S221 (Mad Jonru stage 9): Whispers from the Epitaph in lua/effects/jonru_spells.lua (docs/dev/jonru_deck_plan.md,
-- row 9; docs/decisions.md "Mad Jonru deck stages 9-10").
--
--   Whispers from the Epitaph (channel, elite, 3): "Choose one (X is the number of cards in your discard pile):
--   * Look at the top X cards from your deck. Add one to your hand and shuffle the rest into your deck. * An opponent
--   reveals X cards from their hand. You may choose one of the revealed cards for them to discard."
--
-- Rulings: X is counted when the spell resolves and never counts the card itself; X can be 0 (nothing happens). The
-- opponent chooses what to reveal (one prompt per card, at their seat); the revealed cards are public; the caster may
-- decline the discard; nothing of the hand leaks beyond what is revealed; a reload settles the keep (the first card
-- looked at) and abandons a reveal (no card moves).
--
-- Every unit and card is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local WHISPERS = "Whispers from the Epitaph"
local RAIDER = "Boneclaw Raider"
local LEECH = "Corpseleech" -- basic 2
local HEAL = "Healing Light" -- channel 2
local CHIMER = "Chimer Improvement" -- swift 3
local HARVEST = "Body Harvest" -- swift 2
local ATROCITY = "Preserved Atrocity" -- elite 6
local GARGOYLE = "Spellbound Gargoyle" -- basic 3

local said, told, real_print, real_tell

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
    APSkills.reset()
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
        State.players[pk].deck = {}
        State.players[pk].discard = {}
        State.players[pk].banish = {}
        State.players[pk].echo = 10
    end
    Bot._levels = {}
    Bot._cast_plan = nil
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    said, told = {}, {}
    real_print = _G.printToAll
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
    real_tell = Bridge.tell
    Bridge.tell = function(pk, msg)
        told[#told + 1] = tostring(pk) .. ": " .. tostring(msg)
    end
end)

after_each(function()
    _G.printToAll = real_print
    Bridge.tell = real_tell
    State.set_bot_driving(false)
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.pending_decision = nil
    State._decision_queue = {}
    State.current_activation = nil
    State.bot_players = {}
    Flow._record = nil
    Bot._levels = {}
    Bot._cast_plan = nil
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function chat()
    return table.concat(said, "\n")
end

local function logged()
    return table.concat(GameLog.lines(), " | ")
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

local function keys()
    local out = {}
    for _, o in ipairs((State.pending_decision.context or {}).options or {}) do
        out[#out + 1] = o.key
    end
    return out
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

---Red's Raider `a` active, Blue's Raider `e` far away. Red holds Whispers.
local function board()
    card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
    card_unit("e", "player2", { 20, 1, 20 }, RAIDER)
    activate("a")
end

---Red casts Whispers in mode `mode`; returns the cast's result box (filled when the tail runs).
local function cast(mode)
    table.insert(State.players.player1.hand, WHISPERS)
    local got = {}
    Spells.play_spell("player1", WHISPERS, { mode }, function(r)
        got[#got + 1] = r
    end)
    return got
end

local function ask(step, seat)
    local d = State.pending_decision
    assert.is_table(d, "a prompt is up: " .. chat())
    assert.are.equal("ability_choice", d.type)
    assert.are.equal(WHISPERS, d.context.source)
    assert.are.equal(step, d.context.data.step)
    assert.are.equal(seat, d.player_key)
    return d
end

-- =========================================================================
describe("S221 W0 -- the card", function()
    it("W0a. a supported elite channel of 3 echo with one mode slot (look / reveal)", function()
        local c = CARD_DB[WHISPERS]
        assert.is_table(c)
        assert.are.equal("channel", c.card_type)
        assert.are.equal("elite", c.rank)
        assert.are.equal(3, c.echo_cost)
        assert.is_nil(c.unsupported)
        local def = Spells.DEFINITIONS[WHISPERS]
        assert.are.equal("channel", def.spell_type)
        assert.are.equal(3, def.echo_cost)
        assert.are.equal("whispers_epitaph", def.effect)
        assert.are.equal(1, #def.target_slots)
        assert.are.equal("mode", def.target_slots[1].kind)
        local vals = {}
        for _, o in ipairs(def.target_slots[1].options()) do
            vals[#vals + 1] = o.value
        end
        assert.are.same({ "look", "reveal" }, vals)
        assert.are.equal("no_unit", MysticReverberation.CLASS[WHISPERS])
        assert.is_table(CARD_SPAWN_DB[WHISPERS])
    end)
end)

-- =========================================================================
describe("S221 W1 -- mode look", function()
    it("W1a. X is the discard pile at resolution, without the card itself: the caster keeps one, hidden", function()
        board()
        State.players.player1.discard = { HEAL, LEECH }
        State.players.player1.deck = { GARGOYLE, ATROCITY, CHIMER, HARVEST, LEECH }
        local got = cast("look")
        local d = ask("keep", "player1")
        assert.are.same({ GARGOYLE, ATROCITY }, keys(), "X = 2: the top two")
        assert.is_true(d.context.mandatory == true, "'Add one' is not optional")
        assert.are.equal(0, #got, "the cast waits for the keep")
        assert.is_truthy(chat():find("looks at the top 2 cards of their deck (X = 2)", 1, true), chat())
        State.resolve_decision(ATROCITY)
        assert.are.equal(1, count(State.players.player1.hand, ATROCITY))
        assert.are.equal(4, #State.players.player1.deck)
        assert.are.equal(0, count(State.players.player1.deck, ATROCITY))
        assert.are.equal(1, count(State.players.player1.deck, GARGOYLE), "the rest goes back into the deck")
        assert.are.equal(1, #got, "the tail ran once")
        assert.are.equal(1, count(State.players.player1.discard, WHISPERS), "the card is discarded after")
        assert.are.equal(3, #State.players.player1.discard)
        -- the kept card is named to the caster only
        assert.is_nil(chat():find(ATROCITY, 1, true), chat())
        assert.is_nil(logged():find(ATROCITY, 1, true), logged())
        assert.is_truthy(table.concat(told, "\n"):find(ATROCITY, 1, true))
        assert.is_truthy(logged():find("adds one of the 2 cards looked at", 1, true), logged())
    end)

    it("W1b. X = 0: nothing is looked at, nothing moves, no prompt", function()
        board()
        State.players.player1.deck = { GARGOYLE, ATROCITY }
        local got = cast("look")
        assert.is_nil(State.pending_decision)
        assert.are.same({ GARGOYLE, ATROCITY }, State.players.player1.deck)
        assert.are.same({}, State.players.player1.hand)
        assert.are.equal(1, #got)
        assert.is_truthy(chat():find("X = 0", 1, true), chat())
        assert.are.same({ WHISPERS }, State.players.player1.discard)
    end)

    it("W1c. X larger than the deck: the whole deck; one card is added with no question", function()
        board()
        State.players.player1.discard = { HEAL, LEECH, HEAL }
        State.players.player1.deck = { GARGOYLE }
        cast("look")
        assert.is_nil(State.pending_decision)
        assert.are.same({ GARGOYLE }, State.players.player1.hand)
        assert.are.same({}, State.players.player1.deck)
    end)

    it("W1d. two copies of one card are one option", function()
        board()
        State.players.player1.discard = { HEAL, LEECH, HEAL }
        State.players.player1.deck = { LEECH, LEECH, GARGOYLE, ATROCITY }
        cast("look")
        ask("keep", "player1")
        assert.are.same({ LEECH, GARGOYLE }, keys())
        State.resolve_decision(LEECH)
        assert.are.equal(1, count(State.players.player1.hand, LEECH))
        assert.are.equal(1, count(State.players.player1.deck, LEECH))
    end)

    it("W1e. an answer naming no card is refused; {auto} takes the first card looked at", function()
        board()
        State.players.player1.discard = { HEAL, LEECH }
        State.players.player1.deck = { GARGOYLE, ATROCITY, CHIMER }
        cast("look")
        ask("keep", "player1")
        State.resolve_decision({ auto = true })
        assert.are.same({ GARGOYLE }, State.players.player1.hand)
    end)
end)

-- =========================================================================
describe("S221 W2 -- mode reveal", function()
    it("W2a. the opponent chooses the X cards at their seat; they are public; the caster discards one", function()
        board()
        State.players.player1.discard = { HEAL, LEECH }
        State.players.player2.hand = { HEAL, ATROCITY, CHIMER, HARVEST }
        local got = cast("reveal")
        local d = ask("reveal", "player2")
        assert.is_true(d.context.mandatory == true, "the opponent must reveal")
        assert.are.same({ HEAL, ATROCITY, CHIMER, HARVEST }, keys())
        assert.is_nil(chat():find(ATROCITY, 1, true), "nothing is revealed yet")
        State.resolve_decision(CHIMER)
        ask("reveal", "player2")
        assert.are.same({ HEAL, ATROCITY, HARVEST }, keys(), "a revealed card is not offered again")
        State.resolve_decision(HARVEST)
        ask("discard", "player1")
        assert.are.same({ CHIMER, HARVEST, "none" }, keys())
        assert.is_truthy(chat():find("reveals 2 cards (X = 2): " .. CHIMER .. ", " .. HARVEST, 1, true), chat())
        assert.is_truthy(logged():find(CHIMER .. ", " .. HARVEST, 1, true), logged())
        -- the hand beyond the revealed cards never leaks
        assert.is_nil(chat():find(ATROCITY, 1, true), chat())
        assert.is_nil(logged():find(ATROCITY, 1, true), logged())
        assert.are.equal(0, #got)
        State.resolve_decision(CHIMER)
        assert.are.same({ HEAL, ATROCITY, HARVEST }, State.players.player2.hand)
        assert.are.equal(1, count(State.players.player2.discard, CHIMER))
        assert.is_truthy(logged():find("chooses " .. CHIMER, 1, true), logged())
        assert.are.equal(1, #got)
        assert.are.equal(1, count(State.players.player1.discard, WHISPERS))
    end)

    it("W2b. the caster may decline: nothing is discarded", function()
        board()
        State.players.player1.discard = { HEAL }
        State.players.player2.hand = { HEAL, ATROCITY }
        cast("reveal")
        ask("reveal", "player2")
        State.resolve_decision(ATROCITY)
        ask("discard", "player1")
        State.resolve_decision("none")
        assert.are.same({ HEAL, ATROCITY }, State.players.player2.hand)
        assert.are.same({}, State.players.player2.discard)
        assert.is_truthy(chat():find("discard none", 1, true), chat())
    end)

    it("W2b'. the discard prompt's fallback (a timeout, a fault exit) discards nothing", function()
        board()
        State.players.player1.discard = { HEAL }
        State.players.player2.hand = { HEAL, ATROCITY }
        cast("reveal")
        ask("reveal", "player2")
        State.resolve_decision(ATROCITY)
        ask("discard", "player1")
        State.resolve_decision({ auto = true })
        assert.are.same({ HEAL, ATROCITY }, State.players.player2.hand)
        assert.are.same({}, State.players.player2.discard)
    end)

    it("W2c. X at least the hand: the whole hand is revealed with no question to the opponent", function()
        board()
        State.players.player1.discard = { HEAL, LEECH, HEAL }
        State.players.player2.hand = { CHIMER, LEECH }
        cast("reveal")
        ask("discard", "player1")
        assert.are.same({ CHIMER, LEECH, "none" }, keys())
    end)

    it("W2d. copies: two copies may both be revealed", function()
        board()
        State.players.player1.discard = { HEAL, LEECH }
        State.players.player2.hand = { LEECH, LEECH, CHIMER }
        cast("reveal")
        ask("reveal", "player2")
        assert.are.same({ LEECH, CHIMER }, keys())
        State.resolve_decision(LEECH)
        ask("reveal", "player2")
        assert.are.same({ LEECH, CHIMER }, keys(), "one copy is left to reveal")
        State.resolve_decision(LEECH)
        ask("discard", "player1")
        assert.are.same({ LEECH, "none" }, keys())
    end)

    it("W2e. X = 0, or an empty hand: nothing is revealed and nothing moves", function()
        board()
        State.players.player2.hand = { CHIMER }
        cast("reveal")
        assert.is_nil(State.pending_decision)
        assert.are.same({ CHIMER }, State.players.player2.hand)
        reset_all()
        board()
        State.players.player1.discard = { HEAL }
        cast("reveal")
        assert.is_nil(State.pending_decision)
        assert.is_truthy(chat():find("no card in hand", 1, true), chat())
    end)

    it("W2f. an undriven bot opponent reveals with no prompt", function()
        board()
        State.bot_players = { player2 = true }
        State.players.player1.discard = { HEAL }
        State.players.player2.hand = { CHIMER, ATROCITY }
        cast("reveal")
        ask("discard", "player1")
        assert.are.same({ CHIMER, "none" }, keys())
    end)
end)

-- =========================================================================
describe("S221 W3 -- reload", function()
    it("W3a. a keep lost to a reload is made with the first card looked at (no card lost or duplicated)", function()
        board()
        State.players.player1.discard = { HEAL, LEECH }
        State.players.player1.deck = { GARGOYLE, ATROCITY, CHIMER }
        cast("look")
        local ctx = Flow.sanitize and Flow.sanitize(State.pending_decision.context) or State.pending_decision.context
        assert.are.equal(GARGOYLE, Templates.settle_lost_choice(ctx), "the fallback label")
        assert.are.same({ GARGOYLE }, State.players.player1.hand)
        assert.are.equal(2, #State.players.player1.deck)
        assert.are.equal(0, count(State.players.player1.deck, GARGOYLE))
    end)

    it("W3b. a keep whose deck top changed is not made (nothing moves)", function()
        board()
        State.players.player1.discard = { HEAL, LEECH }
        State.players.player1.deck = { GARGOYLE, ATROCITY, CHIMER }
        cast("look")
        local ctx = State.pending_decision.context
        State.players.player1.deck = { CHIMER, GARGOYLE, ATROCITY }
        assert.is_nil(Templates.settle_lost_choice(ctx))
        assert.are.same({}, State.players.player1.hand)
    end)

    it("W3c. a reveal lost to a reload moves no card", function()
        board()
        State.players.player1.discard = { HEAL }
        State.players.player2.hand = { CHIMER, ATROCITY }
        cast("reveal")
        local ctx = State.pending_decision.context
        assert.is_nil(Templates.settle_lost_choice(ctx))
        assert.are.same({ CHIMER, ATROCITY }, State.players.player2.hand)
        assert.are.same({}, State.players.player2.discard)
    end)
end)

-- =========================================================================
describe("S221 W4 -- the bot and the agent", function()
    it("W4a. the cast plan: reveal when the opponent holds a card and X >= 2; look otherwise; none below", function()
        State.bot_players = { player1 = true }
        Bot._levels = { player1 = "normal" }
        State.players.player1.discard = { HEAL }
        State.players.player2.hand = { CHIMER }
        assert.is_nil(Bot.whispers_plan("player1"), "X = 1")
        State.players.player1.discard = { HEAL, LEECH }
        assert.are.equal("reveal", Bot.whispers_plan("player1").cards[1])
        State.players.player2.hand = {}
        State.players.player1.deck = { GARGOYLE, ATROCITY }
        assert.are.equal("look", Bot.whispers_plan("player1").cards[1])
        State.players.player1.deck = { GARGOYLE }
        assert.is_nil(Bot.whispers_plan("player1"))
        assert.is_string(Bot.SPELL_EXCLUDED[WHISPERS], "cast on its plan only")
    end)

    it("W4b. the bot keeps the best card, reveals the least valuable, discards the costliest", function()
        Bot._levels = { player1 = "normal", player2 = "normal" }
        local keep = { options = { { key = LEECH }, { key = ATROCITY } }, data = { step = "keep" } }
        local reveal = { options = { { key = LEECH }, { key = ATROCITY } }, data = { step = "reveal" } }
        local discard = {
            options = { { key = LEECH }, { key = ATROCITY }, { key = "none", decline = true } },
            data = { step = "discard" },
        }
        local best = Bot.whispers_pick("player1", keep)
        local least = Bot.whispers_pick("player2", reveal)
        assert.are_not.equal(best, least, "the keep and the reveal read the same order from opposite ends")
        assert.are.equal(ATROCITY, Bot.whispers_pick("player1", discard), "the costliest (6 over 2)")
        -- through the generic answer of the prompt
        local ans = Bot.decision_answers({
            type = "ability_choice",
            player_key = "player1",
            context = { source = WHISPERS, options = discard.options, default = "none", data = discard.data },
        })
        assert.are.equal(ATROCITY, ans[1].value)
    end)

    it("W4c. the agent: the keep is hidden, the reveal and the discard public, each step has its text", function()
        dofile("lua/agent_view.lua")
        local AB = AgentView
        local keep = { source = WHISPERS, data = { step = "keep" }, options = { { key = LEECH } } }
        local rev =
            { source = WHISPERS, data = { step = "reveal", need = 2, revealed = {} }, options = { { key = LEECH } } }
        assert.are.equal("hidden", AB.choice_class("ability_choice", keep))
        assert.are.equal("public", AB.choice_class("ability_choice", rev))
        assert.is_truthy(AB.CHOICE_INFO.ability_choice(nil, nil, keep):find("Add ONE", 1, true))
        assert.is_truthy(AB.CHOICE_INFO.ability_choice(nil, nil, rev):find("reveal 2 cards", 1, true))
        State.players.player1.hand = { WHISPERS }
        State.players.player1.discard = { HEAL, LEECH }
        State.players.player2.hand = { CHIMER }
        local notes = AB.jonru_notes("player1")
        assert.is_truthy(notes[WHISPERS]:find("X = 2", 1, true), notes[WHISPERS])
    end)
end)
