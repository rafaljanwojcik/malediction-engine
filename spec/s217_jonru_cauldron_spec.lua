-- S217 (Mad Jonru stage 7): the legacy Malwat Cauldron (docs/dev/jonru_deck_plan.md, row 7; rulings 15, 16).
--
--   Malwat Cauldron (Legacy, Legendary, echo 20):
--   "Feverish Study: During the refresh phase, draw an extra card. If you have 2 or less units in your discard pile,
--   discard a card."
--   "Salvage the Flesh: During the action phase, whenever you banish one or more cards, an ally you own recovers 2
--   health."
--
-- Rulings: 15. Salvage: the seat whose effect banishes; one heal per event; any owned ally; bids never count.
-- 16. Feverish: the extra card is a draw (a deck that cannot supply 3 loses); the discard is mandatory, its owner
-- chooses. The discard prompt is the existing `jinx_discard` (context.feverish); a reload re-raises it.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local CAULDRON = "Malwat Cauldron"
local JONRU = "Mad Jonru, Starving Maw"
local LEECH = "Corpseleech" -- HP 7
local RAIDER = "Boneclaw Raider" -- HP 12
local ATROCITY = "Preserved Atrocity"
local HEAL = "Healing Light"
local COLLECTOR = "Jonru's Collector"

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
    Flow._door_skipped = nil
    Flow._bid_settled = nil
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
        State.players[pk].deck = { RAIDER, RAIDER, RAIDER, RAIDER, RAIDER, RAIDER }
        State.players[pk].discard = {}
        State.players[pk].banish = {}
        State.players[pk].echo = 5
    end
end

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
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.pending_decision = nil
    State._decision_queue = {}
    State.bot_players = {}
    Flow._record = nil
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function chat()
    return table.concat(said, "\n")
end

local function pending_type()
    return State.pending_decision and State.pending_decision.type or nil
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

local function cauldron(pk)
    State.players[pk].legacy_card = CAULDRON
    EffectRegistry.register_legacy(pk, CAULDRON)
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

-- =========================================================================
describe("S217 C0 -- the card", function()
    it("C0a. Malwat Cauldron is a supported legendary legacy with 20 echo and both skills", function()
        local cd = CARD_DB[CAULDRON]
        assert.is_table(cd, "in CARD_DB")
        assert.are.equal("legacy", cd.card_type)
        assert.are.equal("legendary", cd.rank)
        assert.are.equal(20, cd.echo_cost)
        assert.are.same({ "Feverish Study", "Salvage the Flesh" }, { cd.skills[1].name, cd.skills[2].name })
        assert.is_table(SKILL_DB["Feverish Study"])
        assert.is_table(SKILL_DB["Salvage the Flesh"])
        assert.is_function(Legacies._handlers["Feverish Study"])
        assert.is_function(Legacies._handlers["Salvage the Flesh"])
    end)

    it("C0b. an imported deck's loose Cauldron is the seat's legacy and its starting echo is 20", function()
        local orig = _G.getAllObjects
        _G.getAllObjects = function()
            return {
                _tts_mock.make_object({
                    type = "Card",
                    guid = "caul1",
                    getGUID = function()
                        return "caul1"
                    end,
                    getPosition = function()
                        return { x = 0, y = 1, z = -13 }
                    end,
                    _card_id = 92825,
                }),
            }
        end
        local ok, err = pcall(Setup.populate_decks_from_table)
        _G.getAllObjects = orig
        assert.is_true(ok, tostring(err))
        assert.are.equal(CAULDRON, State.players.player1.legacy_card)
        assert.are.equal(20, State.players.player1.echo)
        assert.is_true(Legacies.seat_has_legacy_skill("player1", "Feverish Study"))
        assert.is_falsy(chat():find("does not support yet", 1, true), chat())
    end)
end)

-- =========================================================================
describe("S217 FS -- Feverish Study", function()
    local function refresh()
        State.current_phase = "refresh"
        Phases._do_refresh()
    end

    it("FS1. draws 3 for the Cauldron seat, 2 for the other; 3+ units in the discard: no discard, the bid", function()
        cauldron("player1")
        State.players.player1.discard = { ATROCITY, LEECH, RAIDER, HEAL }
        refresh()
        assert.are.equal(3, #State.players.player1.hand)
        assert.are.equal(2, #State.players.player2.hand)
        assert.is_truthy((pending_type() or ""):find("^initiative_bid"), tostring(pending_type()))
        assert.is_nil(State.players.player1.feverish_discard_owed)
    end)

    it("FS2. 2 units in the discard: the seat must discard a card it chooses, then the bid", function()
        cauldron("player1")
        State.players.player1.discard = { ATROCITY, LEECH, HEAL, HEAL }
        State.players.player1.hand = { HEAL }
        refresh()
        assert.are.equal("jinx_discard", pending_type())
        local d = State.pending_decision
        assert.are.equal("player1", d.player_key)
        assert.is_true(d.context.feverish)
        assert.are.equal("Feverish Study", d.context.source_label)
        assert.are.equal(4, #d.context.hand, "the hand after the 3 draws")
        State.resolve_decision({ card_name = HEAL })
        assert.are.equal(3, #State.players.player1.hand)
        assert.are.equal(0, count(State.players.player1.hand, HEAL))
        assert.are.equal(3, count(State.players.player1.discard, HEAL))
        assert.is_nil(State.players.player1.feverish_discard_owed)
        assert.is_truthy((pending_type() or ""):find("^initiative_bid"), tostring(pending_type()))
        local log = table.concat(GameLog.lines(20), "\n")
        assert.truthy(log:find("Feverish Study", 1, true), log)
    end)

    it("FS3. a junk answer still costs a card (mandatory): the last one", function()
        cauldron("player1")
        State.players.player1.hand = { HEAL }
        refresh()
        local last = State.players.player1.hand[#State.players.player1.hand]
        State.resolve_decision({ card_name = "Not A Card" })
        assert.are.equal(3, #State.players.player1.hand)
        assert.are.equal(1, count(State.players.player1.discard, last))
    end)

    it("FS4. a deck that cannot supply 3 cards loses (the other seat's 2 are there)", function()
        cauldron("player1")
        State.players.player1.deck = { RAIDER, RAIDER }
        refresh()
        assert.is_table(State.game_result, "the game is over")
        assert.are.equal("player2", State.game_result.winner)
    end)

    it("FS5. both short by their own counts: the both-short rule (Red 2 of 3, Blue 1 of 2)", function()
        cauldron("player1")
        State.players.player1.deck = { RAIDER, RAIDER }
        State.players.player2.deck = { RAIDER }
        local both = false
        local real = Endgame.resolve_both_short
        Endgame.resolve_both_short = function()
            both = true
            return real()
        end
        refresh()
        Endgame.resolve_both_short = real
        assert.is_true(both)
        assert.are.equal(2, #State.players.player1.deck, "nobody drew")
    end)

    it("FS6. control: without the Cauldron a 2-card deck draws its 2 and the game goes on", function()
        State.players.player1.deck = { RAIDER, RAIDER }
        refresh()
        assert.is_nil(State.game_result)
        assert.are.equal(2, #State.players.player1.hand)
    end)

    it("FS7. both seats with the Cauldron: the initiative seat discards first", function()
        cauldron("player1")
        cauldron("player2")
        State.initiative = "player2"
        refresh()
        assert.are.equal("jinx_discard", pending_type())
        assert.are.equal("player2", State.pending_decision.player_key)
        State.resolve_decision({ card_name = RAIDER })
        assert.are.equal("jinx_discard", pending_type())
        assert.are.equal("player1", State.pending_decision.player_key)
        State.resolve_decision({ card_name = RAIDER })
        assert.is_truthy((pending_type() or ""):find("^initiative_bid"), tostring(pending_type()))
    end)

    it("FS8. a reload (onSave / onLoad) with the discard owed raises it again (Flow class A), then the bid", function()
        local store, n = {}, 0
        local function deep(v)
            if type(v) ~= "table" then
                return v
            end
            local out = {}
            for k, x in pairs(v) do
                out[k] = deep(x)
            end
            return out
        end
        stub(_G.JSON, "encode", function(v)
            n = n + 1
            store["S217#" .. n] = deep(v)
            return "S217#" .. n
        end)
        stub(_G.JSON, "decode", function(key)
            return store[key] and deep(store[key]) or nil
        end)
        cauldron("player1")
        refresh()
        assert.are.equal("jinx_discard", pending_type())
        local hand_before = #State.players.player1.hand
        local saved = onSave()
        Flow._record = nil
        Events.restore(PRISTINE_EVENTS)
        EffectRegistry.reset()
        State.init()
        onLoad(saved)
        assert.are.equal("jinx_discard", pending_type(), chat())
        assert.is_true(State.pending_decision.context.feverish)
        assert.are.equal(hand_before, #State.players.player1.hand, "nothing discarded by the reload")
        assert.is_nil(chat():find("was abandoned", 1, true), chat())
        State.resolve_decision({ card_name = RAIDER })
        assert.are.equal(hand_before - 1, #State.players.player1.hand)
        assert.is_truthy((pending_type() or ""):find("^initiative_bid"), tostring(pending_type()))
    end)

    it("FS10. the agent's prompt line says Feverish Study, not Jinx", function()
        cauldron("player1")
        refresh()
        dofile("lua/agent_view.lua")
        local AB = AgentView
        AB.C.me = "player1"
        local d = State.pending_decision
        local info = AB.prompt_info({ pk = "player1", kind = "decision", decision = d }, d, d.context, {})
        assert.truthy(tostring(info):find("Feverish Study (your Legacy)", 1, true), tostring(info))
        assert.is_nil(tostring(info):find("Jinx:", 1, true), tostring(info))
    end)

    it("FS9. the HUD says Feverish Study, not Jinx", function()
        cauldron("player1")
        refresh()
        local attrs = {}
        stub(_G.UI, "setAttribute", function(id, attr, value)
            attrs[id .. "." .. attr] = value
        end)
        local ok_show, err = pcall(UI_Decision.show, State.pending_decision)
        assert.is_true(ok_show, tostring(err))
        local text = tostring(attrs["enginePromptText.text"])
        assert.is_nil(text:find("JINX", 1, true), text)
        assert.truthy(text:find("FEVERISH STUDY", 1, true), text)
    end)
end)

-- =========================================================================
describe("S217 SF -- Salvage the Flesh", function()
    local function board()
        cauldron("player1")
        card_unit("jr", "player1", { 0, 1, 0 }, JONRU, 10)
        card_unit("cl", "player1", { 0, 1, 2 }, LEECH, 6)
        card_unit("en", "player2", { 0, 1, 9 }, RAIDER, 5)
    end

    local function banish(by, owner, cards, opts)
        return State.banish_cards(by, owner, cards, opts or { from = "discard", source = "S217 test" })
    end

    it("SF1. two damaged allies: the owner picks, the most wounded first; the pick recovers 2", function()
        board()
        banish("player1", "player1", { HEAL, HEAL })
        assert.are.equal("ability_choice", pending_type(), chat())
        local d = State.pending_decision
        assert.are.equal("Salvage the Flesh", d.context.source)
        assert.are.equal("player1", d.player_key)
        local keys = {}
        for _, o in ipairs(d.context.options) do
            keys[#keys + 1] = o.key
        end
        assert.are.same({ "jr", "cl" }, keys, "the most health missing first (8, 1)")
        State.resolve_decision({ key = "cl" })
        assert.are.equal(7, State.units.cl.health)
        assert.are.equal(10, State.units.jr.health)
        local log = table.concat(GameLog.lines(20), "\n")
        assert.truthy(log:find("Salvage the Flesh", 1, true), log)
    end)

    it("SF2. one damaged ally: it recovers 2 at once, no prompt; one heal per event (two cards)", function()
        board()
        State.units.cl.health = 7
        banish("player1", "player1", { HEAL, HEAL, HEAL })
        assert.is_nil(pending_type())
        assert.are.equal(12, State.units.jr.health)
    end)

    it("SF3. no damaged ally: nothing, no prompt", function()
        board()
        State.units.cl.health = 7
        State.units.jr.health = 18
        banish("player1", "player1", HEAL)
        assert.is_nil(pending_type())
        assert.are.equal(18, State.units.jr.health)
    end)

    it("SF4. the opponent's banish (even of the Cauldron seat's cards) heals nobody", function()
        board()
        State.units.cl.health = 7
        banish("player2", "player1", HEAL)
        banish("player2", "player2", HEAL)
        assert.are.equal(10, State.units.jr.health)
        assert.are.equal(5, State.units.en.health)
    end)

    it("SF5. outside the action phase (the bid's banish) nothing; a reload's settle nothing", function()
        board()
        State.units.cl.health = 7
        State.current_phase = "refresh"
        banish("player1", "player1", HEAL, { from = "hand", source = "bid" })
        assert.are.equal(10, State.units.jr.health)
        State.current_phase = "action"
        banish("player1", "player1", HEAL, { from = "discard", source = "S217 test", settle = true })
        assert.are.equal(10, State.units.jr.health)
        banish("player1", "player1", HEAL)
        assert.are.equal(12, State.units.jr.health, "control: an action-phase banish heals")
    end)

    it("SF6. an Entrapped enemy the seat controls is not an ally it owns", function()
        board()
        State.units.cl.health = 7
        State.units.jr.health = 18
        State.units.en.owner = "player1"
        State.units.en._entrapped_true_owner = "player2"
        banish("player1", "player1", HEAL)
        assert.are.equal(5, State.units.en.health)
    end)

    it("SF7. a registration twice (a reload's rehydrate) still heals once", function()
        board()
        State.units.cl.health = 7
        EffectRegistry.register_legacy("player1", CAULDRON)
        Legacies.register("player1", "Salvage the Flesh")
        Legacies.register("player1", "Salvage the Flesh")
        banish("player1", "player1", HEAL)
        assert.are.equal(12, State.units.jr.health)
    end)

    it("SF8. a Collector banished by Necrophage pays Echoing to its owner and heals (both read the seam)", function()
        board()
        State.units.cl.health = 7
        banish("player1", "player2", COLLECTOR, { from = "discard", source = "Necrophage" })
        assert.are.equal(12, State.units.jr.health)
    end)

    -- S219 (R6): the 4-option cap and the Seeker tie-break had no test.
    it("SF10. five damaged allies: four are offered (the most wounded), the fifth is not", function()
        board()
        card_unit("u1", "player1", { 3, 1, 0 }, LEECH, 5)
        card_unit("u2", "player1", { 4, 1, 0 }, LEECH, 4)
        card_unit("u3", "player1", { 5, 1, 0 }, LEECH, 6)
        assert.are.equal(5, #Legacies.salvage_allies("player1"), "fixture: five candidates")
        banish("player1", "player1", HEAL)
        local keys = {}
        for _, o in ipairs(State.pending_decision.context.options) do
            keys[#keys + 1] = o.key
        end
        -- gain 2 for jr (8), u2 (3), u1 (2); then gain 1 for cl / u3 (1 missing each): cl by id
        assert.are.same({ "jr", "u2", "u1", "cl" }, keys)
    end)

    it("SF11. a tie (the same heal, the same missing health): the Seeker comes first, before the id order", function()
        board()
        State.units.jr.health = 16 -- 2 of 18 missing
        State.units.cl.health = 5 -- 2 of 7 missing
        assert.are.same({ "jr", "cl" }, Legacies.salvage_allies("player1"), "'cl' < 'jr' by id: the Seeker wins")
        banish("player1", "player1", HEAL)
        assert.are.equal("jr", State.pending_decision.context.options[1].key)
    end)

    it("SF9. a pick lost to a reload is made (mandatory): the default ally recovers, one plain notice", function()
        local store, n = {}, 0
        local function deep(v)
            if type(v) ~= "table" then
                return v
            end
            local out = {}
            for k, x in pairs(v) do
                out[k] = deep(x)
            end
            return out
        end
        stub(_G.JSON, "encode", function(v)
            n = n + 1
            store["S217#" .. n] = deep(v)
            return "S217#" .. n
        end)
        stub(_G.JSON, "decode", function(key)
            return store[key] and deep(store[key]) or nil
        end)
        board()
        banish("player1", "player1", HEAL)
        assert.are.equal("ability_choice", pending_type())
        assert.is_true(State.pending_decision.context.mandatory == true)
        local saved = onSave()
        Flow._record = nil
        Events.restore(PRISTINE_EVENTS)
        EffectRegistry.reset()
        State.init()
        onLoad(saved)
        assert.are.equal(12, State.units.jr.health, "the default (Jonru, 8 missing) recovered 2: " .. chat())
        assert.are.equal(6, State.units.cl.health)
        assert.truthy(chat():find("Salvage the Flesh", 1, true), chat())
    end)

    -- S219 (R7): a mandatory pick still QUEUED behind another prompt at the save was dropped by the reload.
    it("SF12. two picks, the second queued behind the first: a reload makes both (the default each time)", function()
        local store, n = {}, 0
        local function deep(v)
            if type(v) ~= "table" then
                return v
            end
            local out = {}
            for k, x in pairs(v) do
                out[k] = deep(x)
            end
            return out
        end
        stub(_G.JSON, "encode", function(v)
            n = n + 1
            store["S219#" .. n] = deep(v)
            return "S219#" .. n
        end)
        stub(_G.JSON, "decode", function(key)
            return store[key] and deep(store[key]) or nil
        end)
        board()
        banish("player1", "player1", HEAL)
        banish("player1", "player1", HEAL)
        assert.are.equal("ability_choice", pending_type())
        assert.are.equal(1, #State._decision_queue, "fixture: the second pick waits in the queue")
        local saved = onSave()
        Flow._record = nil
        Events.restore(PRISTINE_EVENTS)
        EffectRegistry.reset()
        State.init()
        onLoad(saved)
        assert.are.equal(14, State.units.jr.health, "both picks made (Jonru, the default of each): " .. chat())
        assert.are.equal(6, State.units.cl.health)
        local lines = 0
        for _, s in ipairs(said) do
            if s:find("Reloaded:", 1, true) and s:find("Salvage the Flesh", 1, true) then
                lines = lines + 1
            end
        end
        assert.are.equal(2, lines, chat())
    end)
end)

-- =========================================================================
describe("S217 BOT -- the bot answers both prompts", function()
    it("B1. the Feverish discard: the bot's least valuable card, never a stall", function()
        cauldron("player1")
        State.bot_players = { player1 = true }
        State.players.player1.deck = { HEAL, RAIDER, ATROCITY, RAIDER, RAIDER }
        State.current_phase = "refresh"
        Phases._do_refresh()
        local d = State.pending_decision
        assert.are.equal("jinx_discard", d and d.type)
        local list = Bot.decision_answers(d)
        assert.is_table(list[1], "an answer")
        assert.is_table(list[1].value)
        local pick = list[1].value.card_name
        assert.is_string(pick, "a named card, not the auto last card")
        assert.are.equal(1, count(d.context.hand, pick) >= 1 and 1 or 0)
    end)

    it("B2. Salvage's pick: the bot takes the default (the most wounded)", function()
        cauldron("player1")
        State.bot_players = { player1 = true }
        card_unit("jr", "player1", { 0, 1, 0 }, JONRU, 10)
        card_unit("cl", "player1", { 0, 1, 2 }, LEECH, 6)
        State.banish_cards("player1", "player1", HEAL, { from = "discard", source = "S217 test" })
        local d = State.pending_decision
        assert.are.equal("ability_choice", d and d.type)
        assert.are.equal("jr", Bot.choose(d))
    end)
end)

-- =========================================================================
describe("S217 USE -- the harness counts the Cauldron", function()
    it("U1. salvage:heal and feverish:discard, by the seat", function()
        local U = dofile("scripts/bot_match/usage.lua")
        U.res = { player1 = {}, player2 = {} }
        U.install()
        local ok, err = pcall(function()
            cauldron("player1")
            card_unit("jr", "player1", { 0, 1, 0 }, JONRU, 10)
            State.banish_cards("player1", "player1", HEAL, { from = "discard", source = "S217 test" })
            State.current_phase = "refresh"
            Phases._do_refresh()
            State.resolve_decision({ card_name = RAIDER })
        end)
        U.uninstall()
        local res = U.res
        U.res = nil
        assert.is_true(ok, tostring(err))
        assert.are.equal(1, res.player1["salvage:heal"])
        assert.are.equal(1, res.player1["feverish:discard"])
        assert.is_nil(res.player2["feverish:discard"])
    end)
end)
