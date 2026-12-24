-- S286 -- owner ruling 2026-12-23: Warding Insight after Ark's Vision drew the card (docs/decisions.md).
--
--   Warding Insight: "Whenever a spell you play prevents, cancels, or redirects an effect, look at the top card of
--   your deck. Place it on the top or bottom of your deck."
--   Ark's Vision: "Whenever you look at one or more cards from the top of your deck, you may reveal one of them. If it
--   is a spell, draw that card. Otherwise, place it on top of your deck and gain 2 echo."
--   FAQ (ARK OF LAMENTATION): the reveal comes "Before" the triggering effect finishes; "Does that mean I can then
--   place it at the bottom of the deck afterward? A: Yes."
--
--   Ruling: when Ark's Vision DRAWS the card looked at, Warding Insight stops there ("place it" is the card looked
--   at, now in hand): no second look at the next card, the deck order untouched, a log line says why. A revealed card
--   that is NOT drawn (not a spell) is still placed top or bottom as before. The ruling names Warding Insight only:
--   Death's Whisper ("look at the top card of your deck. You may place it on the bottom of your deck.") keeps its
--   behaviour (it shows the new top card after a draw; an open question for the owner, docs/decisions.md), and so do
--   Molech's Augury and Chaotic Impulse (reveal, then draw / play / discard).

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

local WARD = "Neutralizing Ward" -- a spell: Ark's Vision draws it
local PRIEST = "Valcarist Priest" -- a unit card: Ark's Vision leaves it on top, +2 echo
local RAIDER = "Boneclaw Raider"

local said, notes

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
    Phases._move_continuation = nil
    Phases._action_mode = nil
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
end

local real_print, real_note
before_each(function()
    _tts_mock.snapshot()
    reset_all()
    said, notes = {}, {}
    real_print = _G.printToAll
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
    real_note = GameLog and GameLog.note
    if GameLog then
        GameLog.note = function(t)
            notes[#notes + 1] = tostring(t)
        end
    end
    Legacies.register("player1", "Ark's Vision")
end)

after_each(function()
    _G.printToAll = real_print
    if GameLog then
        GameLog.note = real_note
    end
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.pending_decision = nil
    State._decision_queue = {}
    State.bot_players = {}
    Phases._action_mode = nil
    Terrain.reset()
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function deck(list)
    State.players.player1.deck = list
    State.players.player1.hand = {}
    State.players.player1.discard = {}
    State.players.player1.echo = 5
end

local function pending_type()
    return State.pending_decision and State.pending_decision.type
end

local function said_has(pat)
    for _, s in ipairs(said) do
        if s:find(pat, 1, true) then
            return true
        end
    end
    for _, s in ipairs(notes) do
        if s:find(pat, 1, true) then
            return true
        end
    end
    return false
end

local function prevent_resolved(done)
    Events.fire_async("on_spell_resolved", { player_key = "player1", card_name = "Ward of Valcaris" }, done)
end

describe("S286 Warding Insight after Ark's Vision", function()
    before_each(function()
        Legacies.register("player1", "Warding Insight")
    end)

    it("W1. drawn: no prompt for the next card, the deck order untouched, a log line says why", function()
        deck({ WARD, PRIEST, "C3" })
        local finished = false
        prevent_resolved(function()
            finished = true
        end)
        assert.are.equal("arks_vision", pending_type())
        State.resolve_decision({ card_name = "1" })
        assert.are.same({ WARD }, State.players.player1.hand)
        assert.is_nil(State.pending_decision, "no warding_insight prompt")
        assert.are.same({}, State._decision_queue or {}, "nothing queued for it")
        assert.are.same({ PRIEST, "C3" }, State.players.player1.deck)
        assert.is_true(finished, "the trigger completed")
        assert.is_true(said_has("Ark's Vision drew"), table.concat(said, " | "))
    end)

    it("W2. not drawn (not a spell: +2 echo): the revealed card is placed as before (bottom)", function()
        deck({ PRIEST, WARD, "C3" })
        local finished = false
        prevent_resolved(function()
            finished = true
        end)
        assert.are.equal("arks_vision", pending_type())
        State.resolve_decision({ card_name = "1" })
        assert.are.equal(7, State.players.player1.echo, "Ark's Vision: +2 echo")
        assert.are.equal("warding_insight", pending_type())
        assert.are.equal(PRIEST, State.pending_decision.context.card, "the card looked at and revealed")
        local real_mirror = Bridge.move_deck_top_to_bottom
        Bridge.move_deck_top_to_bottom = function()
            return true
        end
        State.resolve_decision({ place = "bottom" })
        Bridge.move_deck_top_to_bottom = real_mirror
        assert.are.same({ WARD, "C3", PRIEST }, State.players.player1.deck)
        assert.is_true(finished)
        assert.is_false(said_has("Ark's Vision drew"))
    end)

    it("W3. no reveal (declined): the card looked at is placed as before", function()
        deck({ WARD, PRIEST, "C3" })
        local finished = false
        prevent_resolved(function()
            finished = true
        end)
        State.resolve_decision("decline")
        assert.are.equal("warding_insight", pending_type())
        assert.are.equal(WARD, State.pending_decision.context.card)
        State.resolve_decision({ place = "top" })
        assert.are.same({ WARD, PRIEST, "C3" }, State.players.player1.deck)
        assert.is_true(finished)
    end)

    it("W4. revalidate: a not-drawn look queued behind another prompt re-reads the top at promotion", function()
        deck({ PRIEST, WARD, "C3" })
        local blocker_done = false
        State.set_pending_decision({
            type = "blocker",
            player_key = "player2",
            callback = function()
                blocker_done = true
            end,
        })
        local finished = false
        prevent_resolved(function()
            finished = true
        end)
        -- the reveal queues behind the blocker; answer the blocker, then the reveal
        assert.are.equal("blocker", pending_type())
        State.resolve_decision({})
        assert.is_true(blocker_done)
        assert.are.equal("arks_vision", pending_type())
        State.resolve_decision({ card_name = "1" })
        assert.are.equal("warding_insight", pending_type())
        assert.are.equal(PRIEST, State.pending_decision.context.card)
        State.resolve_decision({ place = "top" })
        assert.are.same({ PRIEST, WARD, "C3" }, State.players.player1.deck)
        assert.is_true(finished)
    end)

    it("W5. revalidate: a queued Warding Insight entry rewrites its card from the top at promotion", function()
        deck({ PRIEST, WARD, "C3" })
        local finished = false
        prevent_resolved(function()
            finished = true
        end)
        State.resolve_decision({ card_name = "1" }) -- PRIEST revealed, not drawn
        local entry = State.pending_decision
        assert.are.equal("warding_insight", entry and entry.type)
        -- the rescue path: a prompt raised over it; the deck's top changes meanwhile; the rescued entry is
        -- re-validated when it comes back
        State.set_pending_decision({ type = "clobber", player_key = "player2", callback = function() end })
        State.players.player1.deck = { "C3", PRIEST, WARD }
        State.resolve_decision({})
        assert.are.equal("warding_insight", pending_type(), "the rescued entry is back")
        assert.are.equal("C3", State.pending_decision.context.card, "its card re-read from the top")
        State.resolve_decision({ place = "top" })
        assert.is_true(finished)
    end)

    it(
        "W6. drawn, with another prompt up first: still no Warding Insight prompt once the reveal is answered",
        function()
            deck({ WARD, PRIEST, "C3" })
            State.set_pending_decision({ type = "blocker", player_key = "player2", callback = function() end })
            local finished = false
            prevent_resolved(function()
                finished = true
            end)
            State.resolve_decision({})
            assert.are.equal("arks_vision", pending_type())
            State.resolve_decision({ card_name = "1" })
            assert.is_nil(State.pending_decision)
            assert.are.same({ PRIEST, "C3" }, State.players.player1.deck)
            assert.is_true(finished)
        end
    )
end)

describe("S286 Death's Whisper: not part of the ruling, unchanged (open for the owner)", function()
    local function unit(id, owner, pos, skills)
        State.add_test_unit({ unit_id = id, owner = owner, card_name = RAIDER, position = pos, skills = skills or {} })
    end
    before_each(function()
        Legacies.register("player1", "Death's Whisper")
        unit("b", "player1", { 0, 1, 0 }, { { name = "Death's Whisper", level = 1 } })
        unit("dead", "player2", { 2, 1, 0 })
    end)

    local function defeat(done)
        Events.fire_async("on_unit_defeated", { unit_id = "dead", owner = "player2", card_name = RAIDER }, done)
    end

    it("D1. drawn: as before this ruling, the deaths_whisper prompt shows the new top card", function()
        deck({ WARD, PRIEST, "C3" })
        local finished = false
        defeat(function()
            finished = true
        end)
        assert.are.equal("arks_vision", pending_type())
        State.resolve_decision({ card_name = "1" })
        assert.are.same({ WARD }, State.players.player1.hand)
        assert.are.equal("deaths_whisper", pending_type(), "Death's Whisper still goes on to the next card")
        assert.are.equal(PRIEST, State.pending_decision.context.card, "the new top card")
        assert.is_false(finished)
        assert.is_false(said_has("Ark's Vision drew"), table.concat(said, " | "))
        State.resolve_decision({ place = "top" })
        assert.are.same({ PRIEST, "C3" }, State.players.player1.deck)
        assert.is_true(finished)
    end)

    it("D2. not drawn: the revealed card is offered as before", function()
        deck({ PRIEST, WARD, "C3" })
        local finished = false
        defeat(function()
            finished = true
        end)
        State.resolve_decision({ card_name = "1" })
        assert.are.equal("deaths_whisper", pending_type())
        assert.are.equal(PRIEST, State.pending_decision.context.card)
        State.resolve_decision({ place = "top" })
        assert.is_true(finished)
    end)
end)

describe("S286 the gate itself: only the card looked at, drawn from the top", function()
    -- (review G2 / G3) every caller today looks at one card, so Ark's Vision's index is 1 and its name the card
    -- looked at whenever it draws (Legacies._arks_vision_offer takes the card only from the looked-at position); the
    -- gate's own terms are pinned here
    it("G1. a draw of the card looked at, from the top: the effect stops", function()
        local av = { arks_vision = { index = 1, name = WARD, drawn = true } }
        assert.is_true(Legacies._look_drawn_by_arks_vision("Warding Insight", "player1", WARD, av))
    end)

    it("G2. a draw from another position (index 2) is not the card looked at", function()
        local av = { arks_vision = { index = 2, name = WARD, drawn = true } }
        assert.is_false(Legacies._look_drawn_by_arks_vision("Warding Insight", "player1", WARD, av))
    end)

    it("G3. a draw of another card is not the card looked at", function()
        local av = { arks_vision = { index = 1, name = PRIEST, drawn = true } }
        assert.is_false(Legacies._look_drawn_by_arks_vision("Warding Insight", "player1", WARD, av))
    end)

    it("G4. a reveal that is not drawn does not stop it", function()
        local av = { arks_vision = { index = 1, name = PRIEST, drawn = false } }
        assert.is_false(Legacies._look_drawn_by_arks_vision("Warding Insight", "player1", PRIEST, av))
    end)
end)

describe("S286 Molech's Augury is worded otherwise: unchanged", function()
    it("M1. a drawn reveal still goes on to the next top card (its own text: reveal, then draw or place)", function()
        Legacies.register("player1", "Molech's Augury")
        deck({ WARD, PRIEST, "C3" })
        Events.fire_async("on_spell_played_from_discard", { player_key = "player1" }, function() end)
        State.resolve_decision({ card_name = "1" })
        assert.are.equal("molechs_augury", pending_type())
        assert.are.equal(PRIEST, State.pending_decision.context.card)
    end)
end)
