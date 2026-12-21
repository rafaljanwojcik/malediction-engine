-- S140 -- Ark's Vision on Hunter's Sense and Choice of Brutality, and Chaotic
-- Bargain's real second copy.
--
--   H  Hunter's Sense: "Look at the top three cards of your deck. Add one to
--      your hand, and shuffle the rest into your deck."
--   C  Choice of Brutality: "Look at the top two cards of your deck. Add one to
--      your hand and banish the other. Deal damage to an enemy equal to the
--      cost of the banished card"
--      Ark's Vision: "Whenever you look at one or more cards from the top of
--      your deck, you may reveal one of them. If it is a spell, draw that card.
--      Otherwise, place it on top of your deck and gain 2 echo." FAQ p16: the
--      reveal comes BEFORE the triggering effect finishes. Owner ruling
--      2026-11-16: "Hunter's Sense and Choice of Brutality trigger Ark's Vision;
--      the reveal is offered first, the card's own choice is made from what
--      remains."
--   B  Chaotic Bargain: "On an odd result, discard a card and draw a card."
--      Since S138 the cast copy is out of the hand while it resolves
--      (Spells.hold_cast_card), so a SECOND copy in hand is a real card the
--      discard may take.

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

local RAIDER = "Boneclaw Raider" -- elite, 12 HP, melee only
local WARD = "Neutralizing Ward" -- a swift spell
local LIGHT = "Healing Light" -- a channel spell
local PRIEST = "Valcarist Priest" -- a unit card
local CB = "Chaotic Bargain"
local PICK = "action_select_spell_slot_card_name"

local said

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
    Flow._record = nil
    Phases._deferred_walks = {}
    Phases._move_continuation = nil
    Phases._action_mode = nil
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    Combat._die_override = nil
    Combat._die_override_persist = false
end

local real_print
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
    State._bot_driving = false
    Bot._levels = {}
    Phases._action_mode = nil
    Terrain.reset()
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function pending_type()
    return State.pending_decision and State.pending_decision.type
end

local function deck(list)
    State.players.player1.deck = list
    State.players.player1.hand = {}
    State.players.player1.discard = {}
    State.players.player1.banish = {}
    State.players.player1.echo = 5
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

local function said_has(fragment)
    for _, line in ipairs(said) do
        if line:find(fragment, 1, true) then
            return true
        end
    end
    return false
end

local function option_values(d)
    local out = {}
    for _, o in ipairs((d and d.context and d.context.options) or {}) do
        table.insert(out, type(o) == "table" and o.value or o)
    end
    return out
end

---Call a resolver directly, counting its completion.
local function run(effect, card, targets)
    local done = 0
    local async = Spells._resolvers[effect](Spells.DEFINITIONS[card], targets, "player1", function()
        done = done + 1
    end)
    return async, function()
        return done
    end
end

local function hunters(keep)
    return run("hunters_sense", "Hunter's Sense", { keep })
end

-- =========================================================================
-- H. Hunter's Sense
-- =========================================================================

describe("S140 H -- Hunter's Sense triggers Ark's Vision before its own choice", function()
    before_each(function()
        Legacies.register("player1", "Ark's Vision")
    end)

    it("H1. the look raises the Ark's Vision prompt naming all three cards, before anything moves", function()
        deck({ PRIEST, WARD, LIGHT, "C4", "C5" })
        local async, done = hunters(PRIEST)
        assert.is_true(async == true, "the resolver waits for the reveal")
        assert.are.equal("arks_vision", pending_type())
        assert.are.equal(3, #State.pending_decision.context.entries)
        assert.are.equal(0, done())
        assert.are.same({ PRIEST, WARD, LIGHT, "C4", "C5" }, State.players.player1.deck)
        assert.are.same({}, State.players.player1.hand)
    end)

    it("H2. decline: the cast-time keep, the rest shuffled in", function()
        deck({ PRIEST, WARD, LIGHT, "C4", "C5" })
        local _, done = hunters(WARD)
        State.resolve_decision("decline")
        assert.are.same({ WARD }, State.players.player1.hand)
        assert.are.equal(4, #State.players.player1.deck)
        assert.are.equal(0, count(State.players.player1.deck, WARD))
        assert.are.equal(5, State.players.player1.echo)
        assert.are.equal(1, done())
    end)

    it("H3. Ark's Vision draws a spell that is NOT the keep: the keep still applies to what remains", function()
        deck({ PRIEST, WARD, LIGHT, "C4", "C5" })
        local _, done = hunters(PRIEST)
        State.resolve_decision({ card_name = "2" }) -- reveal WARD, a spell: drawn
        assert.is_nil(pending_type(), "no second choice: the keep is still there")
        assert.are.equal(1, count(State.players.player1.hand, WARD))
        assert.are.equal(1, count(State.players.player1.hand, PRIEST))
        assert.are.equal(2, #State.players.player1.hand)
        assert.are.equal(3, #State.players.player1.deck)
        assert.are.equal(1, count(State.players.player1.deck, LIGHT), "the unkept card went back into the deck")
        assert.are.equal(1, done())
    end)

    it("H4. Ark's Vision draws THE KEEP: the seat chooses again from the two left", function()
        deck({ PRIEST, WARD, LIGHT, "C4", "C5" })
        local _, done = hunters(WARD)
        State.resolve_decision({ card_name = "2" }) -- reveal WARD: drawn
        assert.are.equal(PICK, pending_type(), "a re-choice at resolution")
        local d = State.pending_decision
        assert.are.equal("player1", d.player_key)
        assert.is_true(d.context.mandatory == true, "'Add one to your hand' is compelled")
        assert.are.same({ PRIEST, LIGHT }, option_values(d))
        assert.is_truthy(d.context.prompt:find("Ark's Vision drew " .. WARD, 1, true), d.context.prompt)
        assert.is_falsy(d.context.prompt:find("Red", 1, true), "the seat badge names the player, not the sentence")
        assert.are.equal(0, done(), "the cast waits for the choice")
        assert.are.same({ WARD }, State.players.player1.hand)
        State.resolve_decision({ card_name = LIGHT })
        assert.are.equal(1, count(State.players.player1.hand, LIGHT))
        assert.are.equal(0, count(State.players.player1.hand, PRIEST))
        assert.are.equal(3, #State.players.player1.deck)
        assert.are.equal(1, count(State.players.player1.deck, PRIEST))
        assert.are.equal(1, done())
    end)

    it("H5. an unusable answer to the re-choice adds the first card left, and finishes once", function()
        deck({ PRIEST, WARD, LIGHT, "C4" })
        local _, done = hunters(WARD)
        State.resolve_decision({ card_name = "2" })
        assert.are.equal(PICK, pending_type())
        State.resolve_decision("decline")
        assert.is_nil(pending_type())
        assert.are.equal(1, count(State.players.player1.hand, PRIEST))
        assert.are.equal(1, done())
    end)

    it("H5b. a refused re-choice render adds the first card left, and finishes once", function()
        deck({ PRIEST, WARD, LIGHT, "C4" })
        local _, done = hunters(WARD)
        State.resolve_decision({ card_name = "2" })
        local d = State.pending_decision
        State.pending_decision = nil
        d.on_refused()
        assert.are.equal(1, count(State.players.player1.hand, PRIEST))
        assert.are.equal(1, done())
    end)

    it("H5c. a re-choice displaced by another prompt is refused: the first card left, one completion", function()
        deck({ PRIEST, WARD, LIGHT, "C4" })
        local _, done = hunters(WARD)
        State.resolve_decision({ card_name = "2" })
        assert.are.equal(PICK, pending_type())
        State.set_pending_decision({ type = "die_roll", player_key = "player2", callback = function() end })
        assert.are.equal(1, count(State.players.player1.hand, PRIEST), "the clobbered choice still adds a card")
        assert.are.equal(1, done())
    end)

    it("H5d. a completion that throws downstream is not re-run by the guard around the look", function()
        deck({ PRIEST, WARD, LIGHT, "C4" })
        local calls = 0
        local ok = pcall(
            Spells._resolvers["hunters_sense"],
            Spells.DEFINITIONS["Hunter's Sense"],
            { PRIEST },
            "player1",
            function()
                calls = calls + 1
                error("downstream tail fault")
            end
        )
        State.resolve_decision("decline")
        assert.is_true(ok)
        assert.are.equal(1, calls, "resolver_done runs exactly once")
    end)

    it("H6. the re-choice renders on the HUD, and every bot level answers it with a card left", function()
        deck({ PRIEST, WARD, LIGHT, "C4" })
        hunters(WARD)
        State.resolve_decision({ card_name = "2" })
        local d = State.pending_decision
        assert.is_true(UI_Decision.show(d) == true)
        for _, level in ipairs({ "easy", "normal", "hard" }) do
            Bot._levels = { player1 = level }
            local v = Bot.choose(d)
            assert.is_true(type(v) == "table", level .. " answers")
            assert.is_true(v.card_name == PRIEST or v.card_name == LIGHT, level .. ": " .. tostring(v.card_name))
        end
    end)

    it("H7. an undriven bot seat is not asked: it takes the first card left", function()
        State.bot_players = { player1 = true }
        State._bot_driving = false
        deck({ PRIEST, WARD, LIGHT, "C4" })
        local _, done = hunters(WARD) -- Ark's Vision's default reveals WARD (the first spell)
        assert.is_nil(pending_type())
        assert.are.equal(1, count(State.players.player1.hand, WARD))
        assert.are.equal(1, count(State.players.player1.hand, PRIEST))
        assert.are.equal(1, done())
    end)

    it("H8. a stale deck (the top is no longer the looked-at cards) is left untouched", function()
        deck({ PRIEST, WARD, LIGHT, "C4" })
        local _, done = hunters(WARD)
        State.players.player1.deck = { "C4", PRIEST, WARD, LIGHT }
        State.resolve_decision("decline")
        assert.are.same({ "C4", PRIEST, WARD, LIGHT }, State.players.player1.deck)
        assert.are.same({}, State.players.player1.hand)
        assert.is_true(said_has("[Hunter's Sense] the top of the deck is no longer"))
        assert.are.equal(1, done())
    end)

    it("H8b. stale after a draw: the two left are no longer on top -- untouched", function()
        deck({ PRIEST, WARD, LIGHT, "C4" })
        local _, done = hunters(PRIEST)
        -- Ark's Vision draws WARD; while its take is in flight the top changes.
        local real = Phases.mirror_deck_takes_no_shuffle
        Phases.mirror_deck_takes_no_shuffle = function(_pk, _takes, on_done)
            table.insert(State.players.player1.deck, 1, "Intruder")
            on_done({ { ok = true } })
        end
        local ok, err = pcall(State.resolve_decision, { card_name = "2" })
        Phases.mirror_deck_takes_no_shuffle = real
        assert.is_true(ok, tostring(err))
        assert.are.same({ WARD }, State.players.player1.hand, "only Ark's Vision's draw")
        assert.are.same({ "Intruder", PRIEST, LIGHT, "C4" }, State.players.player1.deck)
        assert.is_true(said_has("[Hunter's Sense] the top of the deck is no longer"))
        assert.are.equal(1, done())
    end)

    it("H9. a non-spell reveal: +2 echo, the keep as chosen", function()
        deck({ PRIEST, WARD, LIGHT, "C4" })
        local _, done = hunters(PRIEST)
        State.resolve_decision({ card_name = "1" }) -- PRIEST, not a spell
        assert.are.equal(7, State.players.player1.echo)
        assert.are.same({ PRIEST }, State.players.player1.hand)
        assert.are.equal(3, #State.players.player1.deck)
        assert.are.equal(1, done())
    end)

    it("H10. a deck of ONE card that Ark's Vision draws: nothing left, finishes once", function()
        deck({ WARD })
        local _, done = hunters(WARD)
        State.resolve_decision({ card_name = "1" })
        assert.is_nil(pending_type())
        assert.are.same({ WARD }, State.players.player1.hand)
        assert.are.same({}, State.players.player1.deck)
        assert.are.equal(1, done())
    end)

    it("H11. two copies of the keep: Ark's Vision draws one, the other is kept with no re-choice", function()
        deck({ WARD, WARD, PRIEST, "C4" })
        local _, done = hunters(WARD)
        State.resolve_decision({ card_name = "1" })
        assert.is_nil(pending_type())
        assert.are.equal(2, count(State.players.player1.hand, WARD))
        assert.are.equal(1, count(State.players.player1.deck, PRIEST))
        assert.are.equal(1, done())
    end)

    it("H12. the walk does not look: the cast-time picker raises, and no Ark's Vision prompt", function()
        deck({ PRIEST, WARD, LIGHT, "C4" })
        local got = nil
        -- S276: a look at the deck top is asked after the payment (Phases.slot_commits_cast); this bare walk
        -- (nothing paid) asks it now, as the resumed walk does.
        Phases._walk_target_slots("player1", "Hunter's Sense", Spells.DEFINITIONS["Hunter's Sense"], {
            no_defer = true,
            on_targets = function(t)
                got = t
            end,
        })
        assert.are.equal(PICK, pending_type())
        State.resolve_decision({ card_name = WARD })
        assert.are.same({ WARD }, got)
        assert.is_nil(pending_type(), "the walk fired no on_cards_peeked")
        assert.are.same({ PRIEST, WARD, LIGHT, "C4" }, State.players.player1.deck)
    end)
end)

describe("S140 H0 -- Hunter's Sense without Ark's Vision is unchanged", function()
    it("H0. synchronous: no prompt, the keep in hand, the rest in the deck", function()
        deck({ PRIEST, WARD, LIGHT, "C4" })
        local _, done = hunters(LIGHT)
        assert.is_nil(pending_type())
        assert.are.same({ LIGHT }, State.players.player1.hand)
        assert.are.equal(3, #State.players.player1.deck)
        assert.are.equal(1, done())
    end)
end)

-- =========================================================================
-- C. Choice of Brutality
-- =========================================================================

local function enemy(hp)
    State.add_test_unit({
        unit_id = "foe",
        owner = "player2",
        card_name = RAIDER,
        position = { 5, 1, 5 },
        max_health = hp,
        health = hp,
    })
    return "foe"
end

local function brutality(keep, target)
    return run("choice_of_brutality", "Choice of Brutality", { keep, target })
end

describe("S140 C -- Choice of Brutality triggers Ark's Vision before its own choice", function()
    before_each(function()
        Legacies.register("player1", "Ark's Vision")
    end)

    it("C1. the look raises the Ark's Vision prompt naming both cards, before anything moves", function()
        deck({ WARD, PRIEST, "C3" })
        enemy(20)
        local async, done = brutality(WARD, "foe")
        assert.is_true(async == true)
        assert.are.equal("arks_vision", pending_type())
        assert.are.equal(2, #State.pending_decision.context.entries)
        assert.are.same({ WARD, PRIEST, "C3" }, State.players.player1.deck)
        assert.are.same({}, State.players.player1.banish)
        assert.are.equal(0, done())
    end)

    it("C2. decline: keep and banish as chosen, damage the banished card's cost", function()
        deck({ WARD, PRIEST, "C3" })
        enemy(20)
        local _, done = brutality(WARD, "foe")
        State.resolve_decision("decline")
        assert.are.same({ WARD }, State.players.player1.hand)
        assert.are.same({ PRIEST }, State.players.player1.banish)
        assert.are.same({ "C3" }, State.players.player1.deck)
        assert.are.equal(20 - Config.printed_echo_cost(PRIEST), State.units.foe.health)
        assert.are.equal(1, done())
    end)

    it("C3. Ark's Vision draws the card that would be banished: the keep to hand, no banish, no damage", function()
        deck({ PRIEST, WARD, "C3" })
        enemy(20)
        local _, done = brutality(PRIEST, "foe")
        State.resolve_decision({ card_name = "2" }) -- WARD drawn
        assert.is_nil(pending_type())
        assert.are.equal(1, count(State.players.player1.hand, WARD))
        assert.are.equal(1, count(State.players.player1.hand, PRIEST))
        assert.are.same({}, State.players.player1.banish)
        assert.are.same({ "C3" }, State.players.player1.deck)
        assert.are.equal(20, State.units.foe.health)
        assert.is_true(said_has("[Choice of Brutality]"))
        assert.are.equal(1, done())
    end)

    it("C4. Ark's Vision draws THE KEEP: the one card left goes to hand, no banish, no damage", function()
        deck({ WARD, PRIEST, "C3" })
        enemy(20)
        local _, done = brutality(WARD, "foe")
        State.resolve_decision({ card_name = "1" }) -- WARD drawn
        assert.is_nil(pending_type(), "one card left: nothing to choose between")
        assert.are.equal(1, count(State.players.player1.hand, WARD))
        assert.are.equal(1, count(State.players.player1.hand, PRIEST))
        assert.are.same({}, State.players.player1.banish)
        assert.are.same({ "C3" }, State.players.player1.deck)
        assert.are.equal(20, State.units.foe.health)
        assert.are.equal(1, done())
    end)

    it("C5. a stale deck is left untouched", function()
        deck({ WARD, PRIEST, "C3" })
        enemy(20)
        local _, done = brutality(WARD, "foe")
        State.players.player1.deck = { PRIEST, WARD, "C3" }
        State.resolve_decision("decline")
        assert.are.same({ PRIEST, WARD, "C3" }, State.players.player1.deck)
        assert.are.same({}, State.players.player1.hand)
        assert.are.same({}, State.players.player1.banish)
        assert.are.equal(20, State.units.foe.health)
        assert.is_true(said_has("[Choice of Brutality] the top of the deck is no longer"))
        assert.are.equal(1, done())
    end)

    it("C5b. stale after a draw: the card left is no longer on top -- untouched", function()
        deck({ WARD, PRIEST, "C3" })
        enemy(20)
        local _, done = brutality(PRIEST, "foe")
        local real = Phases.mirror_deck_takes_no_shuffle
        Phases.mirror_deck_takes_no_shuffle = function(_pk, _takes, on_done)
            table.insert(State.players.player1.deck, 1, "Intruder")
            on_done({ { ok = true } })
        end
        local ok, err = pcall(State.resolve_decision, { card_name = "1" }) -- WARD drawn
        Phases.mirror_deck_takes_no_shuffle = real
        assert.is_true(ok, tostring(err))
        assert.are.same({ WARD }, State.players.player1.hand, "only Ark's Vision's draw")
        assert.are.same({ "Intruder", PRIEST, "C3" }, State.players.player1.deck)
        assert.are.same({}, State.players.player1.banish)
        assert.are.equal(20, State.units.foe.health)
        assert.is_true(said_has("[Choice of Brutality] the top of the deck is no longer"))
        assert.are.equal(1, done())
    end)

    it("C6. a non-spell reveal: +2 echo, keep and banish as chosen", function()
        deck({ WARD, PRIEST, "C3" })
        enemy(20)
        local _, done = brutality(WARD, "foe")
        State.resolve_decision({ card_name = "2" }) -- PRIEST, not a spell
        assert.are.equal(7, State.players.player1.echo)
        assert.are.same({ WARD }, State.players.player1.hand)
        assert.are.same({ PRIEST }, State.players.player1.banish)
        assert.are.equal(1, done())
    end)
end)

describe("S140 C0 -- Choice of Brutality without Ark's Vision is unchanged", function()
    it("C0. no prompt, keep and banish, damage dealt, one completion", function()
        deck({ WARD, PRIEST, "C3" })
        enemy(20)
        local _, done = brutality(PRIEST, "foe")
        assert.is_nil(pending_type())
        assert.are.same({ PRIEST }, State.players.player1.hand)
        assert.are.same({ WARD }, State.players.player1.banish)
        assert.are.equal(20 - Config.printed_echo_cost(WARD), State.units.foe.health)
        assert.are.equal(1, done())
    end)

    it("C0b. with no look emitter loaded the resolver still owns resolver_done (returns true, one call)", function()
        deck({ WARD, PRIEST, "C3" })
        enemy(20)
        local real = Legacies.fire_cards_peeked
        Legacies.fire_cards_peeked = nil
        local ok, async, done = pcall(brutality, PRIEST, "foe")
        Legacies.fire_cards_peeked = real
        assert.is_true(ok, tostring(async))
        assert.is_true(async == true, "true: the dispatcher must not run the tail itself")
        assert.are.equal(1, done())
        assert.are.same({ WARD }, State.players.player1.banish)
    end)
end)

-- =========================================================================
-- B. Chaotic Bargain may discard a real second copy
-- =========================================================================

local function bargain(targets)
    return run("chaotic_bargain", CB, targets)
end

describe("S140 B -- Chaotic Bargain's odd discard may take a second copy", function()
    it("B1. resolver time: the only card in hand is a second copy -- the discard is compelled", function()
        -- The cast copy is held out of the hand (S138), so this IS a real card.
        deck({ "D1", "D2" })
        State.players.player1.hand = { CB }
        bargain({ 3 })
        assert.is_true(said_has("compels a discard"), "refused BY NAME, not a free draw")
        assert.are.same({ CB }, State.players.player1.hand)
        assert.are.equal(2, #State.players.player1.deck)
    end)

    it("B2. resolver time: naming the second copy discards it and draws one", function()
        deck({ "D1", "D2" })
        State.players.player1.hand = { CB }
        bargain({ 3, CB })
        assert.are.same({ "D1" }, State.players.player1.hand)
        assert.are.equal(1, count(State.players.player1.discard, CB))
    end)

    local function walk_options(hand)
        deck({ "D1", "D2" })
        State.players.player1.hand = hand
        Combat._die_override = 3
        -- S276: the roll is asked after the payment (Phases.slot_commits_cast); this bare walk asks it now.
        Phases._walk_target_slots(
            "player1",
            CB,
            Spells.DEFINITIONS[CB],
            { no_defer = true, on_targets = function() end }
        )
        -- The roll slot raises the die prompt first when it is not overridden.
        if pending_type() == "die_roll" then
            State.resolve_decision("roll")
        end
        assert.are.equal(PICK, pending_type())
        return option_values(State.pending_decision)
    end

    it("B3. walk time: one copy in hand is the cast copy -- not offered", function()
        assert.are.same({ "Twin Flames" }, walk_options({ CB, "Twin Flames" }))
    end)

    it("B4. walk time: two copies in hand -- the other copy is offered", function()
        local opts = walk_options({ CB, CB, "Twin Flames" })
        assert.are.equal(1, count(opts, CB))
        assert.are.equal(1, count(opts, "Twin Flames"))
    end)

    it("B5. the full cast discards the OTHER copy, and the cast copy still goes to its pile", function()
        deck({ "D1", "D2" })
        local uid = "cb_caster"
        State.add_test_unit({ unit_id = uid, owner = "player1", card_name = RAIDER, position = { 0, 1, 0 } })
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        Engagement.update()
        Actions.begin_activation(uid)
        State.players.player1.hand = { CB, CB, "Twin Flames" }
        State.players.player1.echo = 10
        local res = Spells.play_spell("player1", CB, { 3, CB })
        assert.is_true(res and res.valid ~= false, "the cast is accepted")
        assert.are.equal(0, count(State.players.player1.hand, CB), "both copies left the hand")
        assert.are.equal(2, count(State.players.player1.discard, CB), "the cast copy AND the discarded copy")
        assert.are.equal(1, count(State.players.player1.hand, "Twin Flames"))
        assert.are.equal(1, count(State.players.player1.hand, "D1"), "and one card drawn")
    end)

    local function caster_activation()
        State.add_test_unit({ unit_id = "cb_caster", owner = "player1", card_name = RAIDER, position = { 0, 1, 0 } })
        State.add_test_unit({ unit_id = "cb_foe", owner = "player2", card_name = RAIDER, position = { 0, 1, 20 } })
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        Engagement.update()
        Actions.begin_activation("cb_caster")
    end

    it("B6. Runefold (cast from the DISCARD): one copy in hand is a real card -- offered and discarded", function()
        -- Fix round M-1: the walk runs while the cast card is still in the
        -- discard pile (Phases._prompt_runefold_pick), so no copy in hand is
        -- the cast copy.
        Legacies.register("player1", "Runefold Acquisition")
        deck({ "D1", "D2" })
        caster_activation()
        State.players.player1.hand = { CB }
        State.players.player1.discard = { CB }
        State.players.player1.echo = 20
        Combat._die_override = 3
        Combat._die_override_persist = true
        Phases._prompt_runefold_pick("cb_caster")
        State.resolve_decision({ card_name = CB })
        if pending_type() == "die_roll" then
            State.resolve_decision("roll")
        end
        assert.are.equal(PICK, pending_type(), "the odd discard picker is raised")
        assert.are.same({ CB }, option_values(State.pending_decision), "the copy in hand is offered")
        State.resolve_decision({ card_name = CB })
        assert.are.equal(0, count(State.players.player1.hand, CB), "the copy in hand was discarded")
        assert.are.equal(1, count(State.players.player1.hand, "D1"), "and one card drawn")
        assert.is_false(said_has("compels a discard"))
    end)

    it("B6b. Spell Recall (the recalled card is in a DISCARD): one copy in hand is offered", function()
        deck({ "D1", "D2" })
        caster_activation()
        -- S276: the roll now comes after the recall is paid (Phases.slot_commits_cast), so the recall itself must be
        -- legal: the caster holds Spell Recall (before, the walk's picker was asked ahead of the skill's own check).
        State.units.cb_caster.skills = { { name = "Spell Recall", level = 1 } }
        EffectRegistry.register_unit_skills("cb_caster")
        State.players.player1.hand = { CB }
        State.players.player1.discard = { CB }
        Combat._die_override = 3
        Combat._die_override_persist = true
        Phases._prompt_recall_spell_target("cb_caster", "Spell Recall", CB, "player1")
        if pending_type() == "die_roll" then
            State.resolve_decision("roll")
        end
        assert.are.equal(PICK, pending_type())
        assert.are.same({ CB }, option_values(State.pending_decision))
    end)

    it("B7. Chaotic Impulse (cast from the deck top, into the hand first): the cast copy is counted", function()
        Legacies.register("player1", "Chaotic Impulse")
        deck({ CB, "D1", "D2" })
        caster_activation()
        State.players.player1.hand = { "Twin Flames" }
        State.players.player1.echo = 20
        Combat._die_override = 3
        Combat._die_override_persist = true
        Events.fire_async("on_unit_defeated", { unit_id = "gone", owner = "player1", card_name = PRIEST })
        if pending_type() == "arks_vision" then
            State.resolve_decision("decline")
        end
        assert.are.equal("chaotic_impulse", pending_type())
        State.resolve_decision({ play = true })
        if pending_type() == "die_roll" then
            State.resolve_decision("roll")
        end
        assert.are.equal(PICK, pending_type())
        assert.are.same({ "Twin Flames" }, option_values(State.pending_decision), "the revealed copy is the cast one")
    end)
end)
