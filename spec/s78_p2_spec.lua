-- S78 (D-3 batch 4, builder P2): four reinforcement-pack channels, until now
-- `effect = "unimplemented"` and refused pre-charge.
--
--   Salvage (basic, 2): "Discard the top two cards of your deck. You may return
--     a basic or elite non-unit card from your discard pile to your hand."
--   Demand Confession (elite, 2): "Reveal a card from your hand. If you do, an
--     opponent may reveal a card of the same cost from their hand. If they
--     don't, look at that opponent's hand and choose a card for them to
--     discard."
--   Triumvirate Liturgy (unique, 5): "Choose two effects and resolve them. An
--     opponent resolves the remaining effect. (1) Draw 2 cards. (2) Refresh an
--     ally. (3) Gain 5 echo."
--   Choice of Malady (unique, 3): "Choose a refreshed non-Seeker enemy. Its
--     owner may exhaust that enemy. If they don't, draw three cards."
--
-- Rulings SV-a, DC-a..c, TL-a, CM-a and the bot / hidden / reload notes are at
-- the top of lua/effects/pack_spells_b.lua; each describe() names its ruling.
-- Every cast goes through the REAL door (Spells.play_spell, wrapped by
-- SpellsSwift) inside a live activation. Real CARD_DB rows throughout.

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
require("effects.pack_spells_b")
require("effects.nartak_spells")
require("effects.jonru_spells")
require("effects.legacies")
require("effects.skills")
require("effects.mystic_reverberation")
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

local PRISTINE_EVENTS = Events.snapshot()

-- Real CARD_DB rows, by what each is in these examples.
local CROSSBOW = "Citadel Crossbowman" -- basic unit, 3
local RAIDER = "Boneclaw Raider" -- elite unit, 6
local SEEKER = "Vorendal, the Dreadheart" -- a seeker
local BARTER = "Barter" -- basic channel, 1
local HEAL = "Healing Light" -- basic channel, 2
local DIEHARD = "Diehard" -- elite swift, 3
local AMULET = "Amulet of Vigor" -- basic attachment, 1
local DEATHS_CALL = "Death's Call" -- unique channel, 5
local AEGIS = "Guardian's Aegis" -- relic, no rank, no cost (reads 0)
local DECIMATION = "Liastrum Decimation" -- elite channel, cost "X" (reads 0)

local lines = {}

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
    Bridge._pending_spell_drop = nil
    Phases._move_continuation = nil
    Phases._action_mode = nil
    Flow._record = nil
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.players.player1.color = "Red"
    State.players.player2.color = "Blue"
end

local function card_unit(id, owner, pos, card_name)
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = card_name,
        position = pos,
        stats = stats,
        max_health = stats.hp,
        base_radius = 0.75,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

local function pending_type()
    return State.pending_decision and State.pending_decision.type or nil
end

local function pending_owner()
    return State.pending_decision and State.pending_decision.player_key or nil
end

local function entry_names()
    local out = {}
    for _, e in ipairs((State.pending_decision.context or {}).entries or {}) do
        out[#out + 1] = e.name
    end
    return out
end

local function count_in(list, card)
    local n = 0
    for _, c in ipairs(list or {}) do
        if c == card then
            n = n + 1
        end
    end
    return n
end

local function said(fragment)
    for _, l in ipairs(lines) do
        if l:find(fragment, 1, true) then
            return l
        end
    end
    return nil
end

---A board: the caster `c` (player1, activated), an enemy `e` (player2).
local function board()
    card_unit("c", "player1", { 0, 1, 0 }, CROSSBOW)
    card_unit("e", "player2", { 10, 1, 10 }, RAIDER)
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
    Actions.begin_activation("c")
end

---Cast `name` from player1's hand through the real door; returns the result
---box (filled by the callback once the cast's tail ran).
local function cast(name, targets, echo)
    table.insert(State.players.player1.hand, name)
    State.players.player1.echo = echo or 20
    local box = {}
    Spells.play_spell("player1", name, targets or {}, function(r)
        box.result = r
    end)
    return box
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    lines = {}
    _G.printToAll = function(msg)
        table.insert(lines, tostring(msg))
    end
end)

after_each(function()
    State.set_bot_driving(false)
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    _tts_mock.restore()
end)

-- =========================================================================
describe("S78 P2 -- the four defs are implemented", function()
    it("I1. each overwrites its S34 stub: a real effect with a resolver, castable", function()
        for name, effect in pairs({
            ["Salvage"] = "salvage",
            ["Demand Confession"] = "demand_confession",
            ["Triumvirate Liturgy"] = "triumvirate_liturgy",
            ["Choice of Malady"] = "choice_of_malady",
        }) do
            local def = Spells.DEFINITIONS[name]
            assert.are.equal(effect, def.effect, name)
            assert.is_function(Spells._resolvers[effect], name)
            assert.are.equal(CARD_DB[name].card_type, def.spell_type, name)
            assert.are.equal(CARD_DB[name].echo_cost, def.echo_cost, name)
        end
        board()
        table.insert(State.players.player1.hand, "Salvage")
        State.players.player1.echo = 10
        assert.is_true(Spells.can_play_spell("player1", "Salvage").valid)
    end)

    it("I2. the cast is paid at the printed cost", function()
        board()
        State.players.player1.deck = {}
        local box = cast("Salvage", {}, 10)
        assert.are.equal(8, State.players.player1.echo)
        assert.is_true(box.result.valid)
    end)
end)

-- =========================================================================
describe("S78 Salvage -- SV-a, the mill", function()
    it("SV1. a deck of 3: the top two go to the discard, in order, and fire on_card_discarded", function()
        board()
        State.players.player1.deck = { HEAL, CROSSBOW, BARTER }
        local seen = {}
        Events.on("on_card_discarded", function(d)
            if d.source == "salvage" then
                seen[#seen + 1] = d.card_name
            end
        end, { source_id = "spec_s78_mill" })
        cast("Salvage")
        assert.are.same({ BARTER }, State.players.player1.deck)
        assert.are.same({ HEAL, CROSSBOW }, seen)
        assert.are.equal(1, count_in(State.players.player1.discard, HEAL))
        assert.are.equal(1, count_in(State.players.player1.discard, CROSSBOW))
        assert.is_truthy(said("discards the top 2 cards of their deck: " .. HEAL .. ", " .. CROSSBOW))
    end)

    it("SV2. a deck of 1 mills that one card", function()
        board()
        State.players.player1.deck = { HEAL }
        cast("Salvage")
        assert.are.same({}, State.players.player1.deck)
        assert.is_truthy(said("discards the top card of their deck: " .. HEAL))
        assert.are.equal("salvage_pick", pending_type(), "the milled card is on offer")
        assert.are.same({ HEAL }, entry_names())
    end)

    it("SV3. an empty deck mills nothing and is NOT a deck-out", function()
        board()
        State.players.player1.deck = {}
        local box = cast("Salvage")
        assert.is_nil(State.players.player1.deck_empty_loss)
        assert.is_falsy(State.game_over)
        assert.is_truthy(said("deck is empty -- nothing is discarded"))
        assert.is_true(box.result.valid, "the cast completes")
        assert.are.same({ "Salvage" }, State.players.player1.discard, "only the cast card")
    end)
end)

-- =========================================================================
describe("S78 Salvage -- SV-a, the return", function()
    it("SV4. offered: basic / elite non-units of the WHOLE pile; not a unit, a unique, a relic", function()
        board()
        State.players.player1.deck = {}
        State.players.player1.discard = { BARTER, DIEHARD, AMULET, CROSSBOW, DEATHS_CALL, AEGIS }
        cast("Salvage")
        assert.are.equal("salvage_pick", pending_type())
        assert.are.equal("player1", pending_owner())
        assert.are.same({ AMULET, BARTER, DIEHARD }, entry_names())
    end)

    it("SV5. the cast Salvage is still in the hand, so it is not on offer; a second copy in the pile is", function()
        board()
        State.players.player1.deck = {}
        State.players.player1.discard = { CROSSBOW }
        cast("Salvage")
        assert.is_nil(pending_type(), "nothing eligible: no prompt (the cast copy is not in the pile)")
        assert.is_truthy(said("nothing returns"))
        reset_all()
        board()
        State.players.player1.deck = {}
        State.players.player1.discard = { "Salvage" }
        cast("Salvage")
        assert.are.same({ "Salvage" }, entry_names())
    end)

    it("SV6. a pick returns it to the hand; the cast card then reaches the discard", function()
        board()
        State.players.player1.deck = { HEAL, CROSSBOW }
        State.players.player1.discard = { BARTER }
        local box = cast("Salvage")
        assert.are.same({ BARTER, HEAL }, entry_names())
        State.resolve_decision({ card_name = HEAL })
        assert.are.equal(1, count_in(State.players.player1.hand, HEAL))
        assert.are.equal(0, count_in(State.players.player1.discard, HEAL))
        assert.are.same({ BARTER, CROSSBOW, "Salvage" }, State.players.player1.discard)
        assert.is_true(box.result.valid)
        assert.is_truthy(said("returns " .. HEAL .. " from the discard pile to their hand"))
    end)

    it("SV7. decline, junk or a name not on offer returns nothing", function()
        for _, answer in ipairs({ "decline", { card_name = CROSSBOW }, { card_name = "Nope" } }) do
            reset_all()
            board()
            State.players.player1.deck = {}
            State.players.player1.discard = { BARTER, CROSSBOW }
            local box = cast("Salvage")
            State.resolve_decision(answer)
            assert.are.same({}, State.players.player1.hand)
            assert.are.same({ BARTER, CROSSBOW, "Salvage" }, State.players.player1.discard)
            assert.is_true(box.result.valid)
        end
    end)

    it("SV8 (FLIPPED S92, M5-ctl-6). a bot seat is asked: its pick returns the card", function()
        State.set_bot_driving(true) -- the bot loop answers (M5-ctl-10)
        -- S92 (M5-ctl-3) FLIPPED: the engine's bot gate is gone -- a bot seat is
        -- asked like any seat and answers through the pending decision (Bot.tick).
        board()
        State.bot_players = { player1 = true }
        State.players.player1.deck = { HEAL }
        local box = cast("Salvage")
        -- catches: the salvage bot gate back (a wasted cast)
        assert.are.equal("salvage_pick", pending_type())
        assert.are.equal("player1", pending_owner())
        State.resolve_decision({ card_name = HEAL })
        assert.are.same({ HEAL }, State.players.player1.hand)
        assert.is_true(box.result.valid)
    end)

    it("SV8u (undriven). a bot seat is never asked and returns nothing", function()
        -- S92 (M5-ctl-10): the roster marks the seat but no bot loop drives
        -- it, so the engine keeps the old gate -- the original pin, kept.
        board()
        State.bot_players = { player1 = true }
        State.players.player1.deck = { HEAL }
        local box = cast("Salvage")
        assert.is_nil(pending_type())
        assert.are.same({}, State.players.player1.hand)
        assert.is_true(box.result.valid)
    end)

    it("SV9. the PHYSICAL card on the pile is placed in the hand zone", function()
        board()
        local anchor = Bridge.pile_anchor("player1", "discard")
        local card = {
            type = "Card",
            getPosition = function()
                return { x = anchor[1], y = anchor[2], z = anchor[3] }
            end,
            getGUID = function()
                return "g-barter"
            end,
            getData = function()
                return {}
            end,
            getName = function()
                return BARTER
            end,
        }
        _G.getAllObjects = function()
            return { card }
        end
        local placed = {}
        local saved = Bridge._place_card_obj_in_hand
        Bridge._place_card_obj_in_hand = function(pk, obj, guid)
            placed[#placed + 1] = { pk = pk, obj = obj, guid = guid }
            return true
        end
        finally(function()
            Bridge._place_card_obj_in_hand = saved
        end)
        State.players.player1.deck = {}
        State.players.player1.discard = { BARTER }
        cast("Salvage")
        State.resolve_decision({ card_name = BARTER })
        assert.are.equal(1, #placed)
        assert.are.equal("player1", placed[1].pk)
        assert.are.equal(card, placed[1].obj)
        assert.are.equal("g-barter", placed[1].guid)
        -- A pile that does not hold the card: a beacon, the logical move stands.
        assert.is_false(PackSpellsB._move_discard_card_to_hand("player1", HEAL))
    end)
end)

-- =========================================================================
describe("S78 Demand Confession -- DC-a, the reveal", function()
    it("DC1. the cast copy is not revealable; another copy is", function()
        board()
        State.players.player1.hand = { BARTER }
        cast("Demand Confession")
        assert.are.equal("demand_confession_reveal", pending_type())
        assert.are.equal("player1", pending_owner())
        assert.are.same({ BARTER }, entry_names())
        reset_all()
        board()
        State.players.player1.hand = { "Demand Confession" }
        cast("Demand Confession")
        assert.are.same({ "Demand Confession" }, entry_names())
    end)

    it("DC2. a hand of only the cast card: nothing to reveal, no prompt, no effect", function()
        board()
        State.players.player2.hand = { HEAL }
        local box = cast("Demand Confession")
        assert.is_nil(pending_type())
        assert.are.same({ HEAL }, State.players.player2.hand)
        assert.is_true(box.result.valid)
    end)

    it("DC3. decline: nothing happens", function()
        board()
        State.players.player1.hand = { BARTER }
        State.players.player2.hand = { AMULET, HEAL }
        local box = cast("Demand Confession")
        State.resolve_decision("decline")
        assert.is_nil(pending_type())
        assert.are.same({ AMULET, HEAL }, State.players.player2.hand)
        assert.is_truthy(said("reveals nothing -- no effect"))
        assert.is_true(box.result.valid)
    end)

    it("DC4. a reveal is one chat line naming the card and its printed cost", function()
        board()
        State.players.player1.hand = { BARTER }
        State.players.player2.hand = { HEAL }
        cast("Demand Confession")
        State.resolve_decision({ card_name = BARTER })
        assert.is_truthy(said("[Demand Confession] Red reveals " .. BARTER .. " (cost 1)."))
    end)

    it("DC5 (FLIPPED S92, M5-ctl-6). a bot caster is asked to reveal", function()
        State.set_bot_driving(true) -- the bot loop answers (M5-ctl-10)
        -- S92 (M5-ctl-3) FLIPPED: the engine's bot gate is gone -- a bot seat is
        -- asked like any seat and answers through the pending decision (Bot.tick).
        board()
        State.bot_players = { player1 = true }
        State.players.player1.hand = { BARTER }
        State.players.player2.hand = { AMULET }
        cast("Demand Confession")
        -- catches: the reveal bot gate back (a wasted cast)
        assert.are.equal("demand_confession_reveal", pending_type())
        assert.are.equal("player1", pending_owner())
    end)

    it("DC5u (undriven). a bot caster is never asked: nothing happens", function()
        -- S92 (M5-ctl-10): the roster marks the seat but no bot loop drives
        -- it, so the engine keeps the old gate -- the original pin, kept.
        board()
        State.bot_players = { player1 = true }
        State.players.player1.hand = { BARTER }
        State.players.player2.hand = { AMULET }
        cast("Demand Confession")
        assert.is_nil(pending_type())
        assert.are.same({ AMULET }, State.players.player2.hand)
    end)
end)

describe("S78 Demand Confession -- DC-b, the opponent's answer", function()
    it("DC6. offered at the OPPONENT's seat, only the cards of that cost; a reveal ends the spell", function()
        board()
        State.players.player1.hand = { BARTER }
        State.players.player2.hand = { DIEHARD, AMULET, HEAL }
        local box = cast("Demand Confession")
        State.resolve_decision({ card_name = BARTER })
        assert.are.equal("demand_confession_answer", pending_type())
        assert.are.equal("player2", pending_owner())
        assert.are.same({ AMULET }, entry_names())
        State.resolve_decision({ card_name = AMULET })
        assert.is_nil(pending_type())
        assert.are.same({ DIEHARD, AMULET, HEAL }, State.players.player2.hand, "nothing is discarded")
        assert.is_truthy(said("Blue reveals " .. AMULET .. " (cost 1)"))
        assert.is_true(box.result.valid)
    end)

    it("DC7. no card of that cost: the prompt is skipped and it counts as don't", function()
        board()
        State.players.player1.hand = { BARTER }
        State.players.player2.hand = { DIEHARD, HEAL }
        cast("Demand Confession")
        State.resolve_decision({ card_name = BARTER })
        assert.are.equal("demand_confession_discard", pending_type())
        assert.is_truthy(said("has no card of cost 1 to reveal"))
    end)

    it("DC8. cost X reads 0, and so does a card with no printed cost", function()
        assert.are.equal("X", CARD_DB[DECIMATION].echo_cost, "fixture drift")
        assert.is_nil(CARD_DB[AEGIS].echo_cost, "fixture drift")
        assert.are.equal(0, PackSpellsB.printed_cost(DECIMATION))
        assert.are.equal(0, PackSpellsB.printed_cost(AEGIS))
        board()
        State.players.player1.hand = { DECIMATION }
        State.players.player2.hand = { AEGIS, HEAL }
        cast("Demand Confession")
        State.resolve_decision({ card_name = DECIMATION })
        assert.is_truthy(said("(cost 0)"))
        assert.are.equal("demand_confession_answer", pending_type())
        assert.are.same({ AEGIS }, entry_names())
    end)

    it("DC9. don't reveal / junk / a non-matching name: the caster looks at the hand", function()
        for _, answer in ipairs({ "decline", { card_name = HEAL }, 42 }) do
            reset_all()
            board()
            State.players.player1.hand = { BARTER }
            State.players.player2.hand = { AMULET, HEAL }
            cast("Demand Confession")
            State.resolve_decision({ card_name = BARTER })
            State.resolve_decision(answer)
            assert.are.equal("demand_confession_discard", pending_type())
            assert.is_truthy(said("Blue does not reveal a card of cost 1"))
        end
    end)

    it("DC10 (FLIPPED S92). a bot opponent is asked whether to reveal", function()
        State.set_bot_driving(true) -- the bot loop answers (M5-ctl-10)
        -- S92 (M5-ctl-3) FLIPPED: the engine's bot gate is gone -- a bot seat is
        -- asked like any seat and answers through the pending decision (Bot.tick).
        board()
        State.bot_players = { player2 = true }
        State.players.player1.hand = { BARTER }
        State.players.player2.hand = { AMULET, HEAL }
        cast("Demand Confession")
        State.resolve_decision({ card_name = BARTER })
        -- catches: the answer bot gate back
        assert.are.equal("demand_confession_answer", pending_type())
        assert.are.equal("player2", pending_owner())
    end)

    it("DC10u (undriven). a bot opponent is never asked: it does not reveal", function()
        -- S92 (M5-ctl-10): the roster marks the seat but no bot loop drives
        -- it, so the engine keeps the old gate -- the original pin, kept.
        board()
        State.bot_players = { player2 = true }
        State.players.player1.hand = { BARTER }
        State.players.player2.hand = { AMULET, HEAL }
        cast("Demand Confession")
        State.resolve_decision({ card_name = BARTER })
        assert.are.equal("demand_confession_discard", pending_type())
        assert.are.equal("player1", pending_owner())
    end)
end)

describe("S78 Demand Confession -- DC-c, the discard", function()
    it("DC11. the caster's picker lists the opponent's whole hand; the pick is discarded", function()
        board()
        State.players.player1.hand = { BARTER }
        State.players.player2.hand = { HEAL, DIEHARD, HEAL }
        local box = cast("Demand Confession")
        State.resolve_decision({ card_name = BARTER })
        assert.are.equal("demand_confession_discard", pending_type())
        assert.are.equal("player1", pending_owner(), "hidden information: the CASTER's prompt")
        assert.are.same({ DIEHARD, HEAL }, entry_names())
        State.resolve_decision({ card_name = HEAL })
        assert.are.same({ DIEHARD, HEAL }, State.players.player2.hand)
        assert.are.same({ HEAL }, State.players.player2.discard)
        assert.are.same({ BARTER }, State.players.player1.hand, "the revealed card stays in hand")
        assert.is_true(box.result.valid)
        -- The opponent's hand is never printed.
        for _, l in ipairs(lines) do
            assert.is_nil(l:find(DIEHARD, 1, true), l)
        end
    end)

    it("DC12. Auto (or a name they no longer hold) discards the first listed", function()
        board()
        State.players.player1.hand = { BARTER }
        State.players.player2.hand = { HEAL, DIEHARD }
        cast("Demand Confession")
        State.resolve_decision({ card_name = BARTER })
        State.resolve_decision({ auto = true })
        assert.are.same({ HEAL }, State.players.player2.hand)
        assert.are.same({ DIEHARD }, State.players.player2.discard)
    end)

    it("DC13. one distinct card: discarded without a prompt; an empty hand: nothing", function()
        board()
        State.players.player1.hand = { BARTER }
        State.players.player2.hand = { HEAL, HEAL }
        cast("Demand Confession")
        State.resolve_decision({ card_name = BARTER })
        assert.is_nil(pending_type())
        assert.are.same({ HEAL }, State.players.player2.hand)
        assert.are.same({ HEAL }, State.players.player2.discard)
        reset_all()
        board()
        State.players.player1.hand = { BARTER }
        State.players.player2.hand = {}
        local box = cast("Demand Confession")
        State.resolve_decision({ card_name = BARTER })
        assert.is_nil(pending_type())
        assert.is_truthy(said("hand is empty -- nothing is discarded"))
        assert.is_true(box.result.valid)
    end)
end)

-- =========================================================================
describe("S78 Triumvirate Liturgy -- TL-a", function()
    local function deck_of(n)
        local d = {}
        for i = 1, n do
            d[i] = (i % 2 == 0) and HEAL or BARTER
        end
        return d
    end

    it("TL1. ONE mode slot at the caster, the three effects in printed order", function()
        local slots = Spells.DEFINITIONS["Triumvirate Liturgy"].target_slots
        assert.are.equal(1, #slots)
        assert.are.equal("mode", slots[1].kind)
        assert.is_nil(slots[1].answered_by, "the CASTER chooses")
        local values = {}
        for _, o in ipairs(slots[1].options) do
            values[#values + 1] = o.value
        end
        assert.are.same({ "draw", "refresh", "echo" }, values)
    end)

    it("TL2. give 'echo': the caster draws 2 and refreshes, then the opponent gains 5", function()
        board()
        State.players.player1.deck = deck_of(3)
        State.players.player2.echo = 4
        local box = cast("Triumvirate Liturgy", { "echo" })
        -- The caster's only exhausted unit is its active one: no choice.
        assert.is_nil(pending_type())
        assert.are.equal(2, #State.players.player1.hand)
        assert.is_false(State.units.c.exhausted)
        assert.are.equal(9, State.players.player2.echo)
        assert.are.equal(15, State.players.player1.echo, "20 - 5, no echo for the caster")
        assert.is_true(box.result.valid)
    end)

    it("TL3. give 'draw': the opponent draws 2 from THEIR deck; the caster refreshes and gains 5", function()
        board()
        State.players.player1.deck = deck_of(3)
        State.players.player2.deck = deck_of(4)
        cast("Triumvirate Liturgy", { "draw" })
        assert.are.equal(0, #State.players.player1.hand)
        assert.are.equal(2, #State.players.player2.hand)
        assert.are.equal(3, #State.players.player1.deck)
        assert.are.equal(20, State.players.player1.echo, "20 - 5 + 5")
    end)

    it("TL4. give 'refresh': the opponent picks one of THEIR exhausted units, at their seat, LAST", function()
        board()
        card_unit("e2", "player2", { 12, 1, 12 }, RAIDER)
        State.units.e.exhausted = true
        State.units.e2.exhausted = true
        State.players.player1.deck = deck_of(2)
        local box = cast("Triumvirate Liturgy", { "refresh" })
        assert.are.equal("triumvirate_refresh", pending_type())
        assert.are.equal("player2", pending_owner())
        assert.are.same({ "e", "e2" }, entry_names())
        -- the caster's two already resolved, in printed order (the cast card
        -- itself is still in the hand until the tail)
        assert.are.equal(2, #State.players.player1.hand - count_in(State.players.player1.hand, "Triumvirate Liturgy"))
        assert.are.equal(20, State.players.player1.echo)
        assert.is_nil(box.result, "the cast waits for the last step")
        State.resolve_decision({ card_name = "e2" })
        assert.is_false(State.units.e2.exhausted)
        assert.is_true(State.units.e.exhausted)
        assert.is_true(box.result.valid)
    end)

    it("TL5. the caster's own refresh is a pick when it has two exhausted units; Auto takes the first", function()
        board()
        card_unit("c2", "player1", { 2, 1, 0 }, CROSSBOW)
        State.units.c2.exhausted = true
        State.players.player1.deck = deck_of(2)
        cast("Triumvirate Liturgy", { "echo" })
        assert.are.equal("triumvirate_refresh", pending_type())
        assert.are.equal("player1", pending_owner())
        assert.are.same({ "c", "c2" }, entry_names())
        State.resolve_decision({ auto = true })
        assert.is_false(State.units.c.exhausted)
        assert.is_true(State.units.c2.exhausted)
    end)

    it("TL6. no exhausted ally: nothing is refreshed, no prompt", function()
        board()
        State.players.player1.deck = deck_of(2)
        cast("Triumvirate Liturgy", { "refresh" })
        assert.is_nil(pending_type())
        assert.is_truthy(said("Blue has no exhausted ally -- nothing is refreshed"))
    end)

    it("TL7. a bot resolving the refresh is never asked: the first sorted", function()
        board()
        card_unit("e2", "player2", { 12, 1, 12 }, RAIDER)
        State.units.e.exhausted = true
        State.units.e2.exhausted = true
        State.bot_players = { player2 = true }
        State.players.player1.deck = deck_of(2)
        cast("Triumvirate Liturgy", { "refresh" })
        assert.is_nil(pending_type())
        assert.is_false(State.units.e.exhausted)
        assert.is_true(State.units.e2.exhausted)
    end)

    it("TL8. the scripted door with no / a wrong effect: an amber line, nothing resolves", function()
        for _, t in ipairs({ {}, { "both" } }) do
            reset_all()
            board()
            State.players.player1.deck = deck_of(2)
            local box = cast("Triumvirate Liturgy", t)
            assert.are.same({ "Triumvirate Liturgy" }, State.players.player1.discard)
            assert.are.equal(0, #State.players.player1.hand)
            assert.is_truthy(said("is not one of its three effects"))
            assert.is_true(box.result.valid)
        end
    end)

    it("TL9. the seat path raises the caster's mode slot first", function()
        board()
        table.insert(State.players.player1.hand, "Triumvirate Liturgy")
        State.players.player1.echo = 20
        Phases._action_spell("player1", "Triumvirate Liturgy")
        assert.are.equal("action_select_spell_slot_mode", pending_type())
        assert.are.equal("player1", pending_owner())
    end)
end)

-- =========================================================================
describe("S78 Choice of Malady -- CM-a", function()
    it("CM1. the picker offers refreshed non-Seeker enemies only", function()
        board()
        card_unit("e2", "player2", { 12, 1, 12 }, RAIDER)
        card_unit("s", "player2", { 14, 1, 14 }, SEEKER)
        card_unit("a", "player1", { 2, 1, 2 }, CROSSBOW)
        assert.are.equal("seeker", CARD_DB[SEEKER].card_type, "fixture drift")
        State.units.e2.exhausted = true
        local def = Spells.DEFINITIONS["Choice of Malady"]
        local got = {}
        for _, t in ipairs(Phases._get_valid_spell_targets("player1", def)) do
            got[#got + 1] = t.unit_id
        end
        table.sort(got)
        assert.are.same({ "e" }, got)
    end)

    it("CM2. asked at the target OWNER's seat; Exhaust exhausts it and the caster draws nothing", function()
        board()
        State.players.player1.deck = { HEAL, HEAL, HEAL }
        local box = cast("Choice of Malady", { "e" })
        assert.are.equal("choice_of_malady", pending_type())
        assert.are.equal("player2", pending_owner())
        State.resolve_decision({ exhaust = true })
        assert.is_true(State.units.e.exhausted)
        assert.are.equal(0, #State.players.player1.hand)
        assert.is_true(box.result.valid)
    end)

    it("CM3. Don't (or junk): the CASTER draws three, the enemy stays refreshed", function()
        for _, answer in ipairs({ { exhaust = false }, "yes" }) do
            reset_all()
            board()
            State.players.player1.deck = { HEAL, BARTER, HEAL, BARTER }
            cast("Choice of Malady", { "e" })
            State.resolve_decision(answer)
            assert.is_falsy(State.units.e.exhausted)
            assert.are.same({ HEAL, BARTER, HEAL }, State.players.player1.hand)
            assert.is_truthy(said("Red draws 3 cards"))
        end
    end)

    it("CM4 (FLIPPED S92). a bot owner is asked; its decline lets the caster draw three", function()
        State.set_bot_driving(true) -- the bot loop answers (M5-ctl-10)
        -- S92 (M5-ctl-3) FLIPPED: the engine's bot gate is gone -- a bot seat is
        -- asked like any seat and answers through the pending decision (Bot.tick).
        board()
        State.bot_players = { player2 = true }
        State.players.player1.deck = { HEAL, HEAL, HEAL }
        cast("Choice of Malady", { "e" })
        -- catches: the malady bot gate back
        assert.are.equal("choice_of_malady", pending_type())
        assert.are.equal("player2", pending_owner())
        State.resolve_decision({ exhaust = false })
        assert.is_falsy(State.units.e.exhausted)
        assert.are.equal(3, #State.players.player1.hand)
    end)

    it("CM4u (undriven). a bot owner is never asked: it does not exhaust, the caster draws three", function()
        -- S92 (M5-ctl-10): the roster marks the seat but no bot loop drives
        -- it, so the engine keeps the old gate -- the original pin, kept.
        board()
        State.bot_players = { player2 = true }
        State.players.player1.deck = { HEAL, HEAL, HEAL }
        cast("Choice of Malady", { "e" })
        assert.is_nil(pending_type())
        assert.is_falsy(State.units.e.exhausted)
        assert.are.equal(3, #State.players.player1.hand)
    end)

    it("CM5. the scripted door re-checks: an exhausted enemy, a Seeker, an ally -- nothing happens", function()
        for _, case in ipairs({ "exhausted", "seeker", "ally" }) do
            reset_all()
            board()
            local tid = "e"
            if case == "exhausted" then
                State.units.e.exhausted = true
            elseif case == "seeker" then
                tid = card_unit("s", "player2", { 14, 1, 14 }, SEEKER)
            else
                tid = card_unit("a", "player1", { 2, 1, 2 }, CROSSBOW)
            end
            State.players.player1.deck = { HEAL, HEAL, HEAL }
            local box = cast("Choice of Malady", { tid })
            assert.is_nil(pending_type(), case)
            assert.are.equal(0, #State.players.player1.hand, case)
            assert.is_truthy(said("-- nothing happens"), case)
            assert.is_true(box.result.valid, case)
        end
    end)
end)

-- =========================================================================
describe("S78 P2 -- Mystic Reverberation (G39)", function()
    it("MR1. Salvage and Demand Confession are no_unit; the two uniques carry no row", function()
        assert.are.equal("no_unit", MysticReverberation.CLASS["Salvage"])
        assert.are.equal("no_unit", MysticReverberation.CLASS["Demand Confession"])
        assert.is_nil(MysticReverberation.CLASS["Triumvirate Liturgy"])
        assert.is_nil(MysticReverberation.CLASS["Choice of Malady"])
        assert.are.equal("unique", CARD_DB["Triumvirate Liturgy"].rank)
        assert.are.equal("unique", CARD_DB["Choice of Malady"].rank)
    end)
end)

-- =========================================================================
describe("S78 P2 -- the HUD prompts", function()
    local texts, actives, saved_set

    before_each(function()
        texts, actives = {}, {}
        saved_set = _G.UI.setAttribute
        _G.UI.setAttribute = function(id, attr, val)
            if attr == "text" then
                texts[id] = val
            elseif attr == "active" then
                actives[id] = val
            end
        end
    end)

    after_each(function()
        _G.UI.setAttribute = saved_set
    end)

    local TYPES = {
        salvage_pick = "SALVAGE",
        demand_confession_reveal = "DEMAND CONFESSION",
        demand_confession_answer = "DEMAND CONFESSION",
        demand_confession_discard = "DEMAND CONFESSION",
        triumvirate_refresh = "TRIUMVIRATE LITURGY",
        choice_of_malady = "CHOICE OF MALADY",
    }

    it("H1. each type renders from an empty context (the in-TTS render sweep), seat never in the sentence", function()
        for ty, head in pairs(TYPES) do
            texts = {}
            assert.is_true(UI_Decision.show({ type = ty, player_key = "player1", context = {} }), ty)
            local t = texts.enginePromptText or ""
            assert.is_truthy(t:find(head, 1, true), ty .. ": " .. t)
            assert.is_nil(t:find("Red", 1, true), ty .. ": " .. t)
        end
    end)

    it("H2. each type is Flow class B", function()
        for ty in pairs(TYPES) do
            assert.are.equal("B", Flow.CLASS[ty], ty)
        end
    end)

    it("H3. the real Salvage raise renders one slot per card; btn1 Decline resolves 'decline'", function()
        board()
        State.players.player1.deck = {}
        State.players.player1.discard = { BARTER, HEAL }
        cast("Salvage")
        local d = State.pending_decision
        assert.is_true(UI_Decision.show(d))
        assert.are.equal("Decline", texts.enginePromptBtn1)
        assert.are.equal("false", actives.enginePromptBtn2, "one button only")
        assert.is_truthy((texts.engineSwiftReactionBtn1 or ""):find(BARTER, 1, true))
        assert.is_truthy((texts.engineSwiftReactionBtn2 or ""):find(HEAL, 1, true))
        onSwiftReactionBtn2Click()
        assert.are.equal(1, count_in(State.players.player1.hand, HEAL))
    end)

    it("H4. Choice of Malady: Exhaust / Don't, and btn2 resolves {exhaust=false}", function()
        board()
        State.players.player1.deck = { HEAL, HEAL, HEAL }
        cast("Choice of Malady", { "e" })
        local d = State.pending_decision
        assert.is_true(UI_Decision.show(d))
        assert.are.equal("Exhaust", texts.enginePromptBtn1)
        assert.are.equal("Don't", texts.enginePromptBtn2)
        assert.is_truthy((texts.enginePromptText or ""):find(RAIDER, 1, true))
        onDecisionBtn2({ color = "Blue" })
        assert.is_falsy(State.units.e.exhausted)
        assert.are.equal(3, #State.players.player1.hand)
    end)

    it("H5. Demand Confession's discard: Auto on btn1 discards the first listed", function()
        board()
        State.players.player1.hand = { BARTER }
        State.players.player2.hand = { HEAL, DIEHARD }
        cast("Demand Confession")
        State.resolve_decision({ card_name = BARTER })
        local d = State.pending_decision
        assert.is_true(UI_Decision.show(d))
        assert.are.equal("Auto", texts.enginePromptBtn1)
        onDecisionBtn1({ color = "Red" })
        assert.are.same({ DIEHARD }, State.players.player2.discard)
    end)
end)

-- =========================================================================
describe("S78 P2 -- reload (G36 class B)", function()
    local store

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

    before_each(function()
        store = {}
        local n = 0
        _G.JSON.encode = function(v)
            n = n + 1
            local key = "S78JSON#" .. n
            store[key] = deep(v)
            return key
        end
        _G.JSON.decode = function(s)
            local v = store[s]
            if v == nil then
                return nil
            end
            return deep(v)
        end
    end)

    local function round_trip()
        local saved = onSave()
        Actions._saved_activation = nil
        Bridge._pending_spell_drop = nil
        Phases._move_continuation = nil
        Phases._action_mode = nil
        Legacies._last_wail_active = false
        SpellsSwift.clear_open_reaction()
        Combat._roll_waiters = {}
        Spells._activation_effects = {}
        Spells._open_tails = {}
        Flow._record = nil
        Events.restore(PRISTINE_EVENTS)
        EffectRegistry.reset()
        State._on_pending_decision = nil
        State.init()
        onLoad(saved)
        State._on_pending_decision = nil
    end

    it("L1. a reload at Salvage's pick: the mill stands, nothing returns, the card settles, one notice", function()
        board()
        State.players.player1.deck = { HEAL, BARTER }
        cast("Salvage")
        assert.are.equal("salvage_pick", pending_type())
        round_trip()
        assert.is_true(pending_type() ~= "salvage_pick", "the pick is not re-raised")
        assert.are.same({}, State.players.player1.deck)
        assert.are.equal(0, count_in(State.players.player1.hand, HEAL))
        assert.are.equal(1, count_in(State.players.player1.discard, "Salvage"), "the paid card is in the pile")
        assert.is_truthy(said("Reloaded: Red's Salvage return was abandoned."))
    end)
end)
