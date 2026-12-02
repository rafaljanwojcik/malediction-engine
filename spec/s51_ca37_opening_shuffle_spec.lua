-- S51 CA-37: every deck is shuffled before the opening seven are drawn.
--
-- Shipped-box seats arrive in bag order and Deck-Importer seats arrive in
-- DECKLIST order; nothing shuffled either before the opening hand was dealt.
-- The fix lives in Bidding.start_mulligan (NOT _mulligan_round, whose
-- one-shuffle-per-mulligan count spec/bridge_spec.lua pins) and is gated on an
-- empty hand, because a reload mid-setup re-enters start_mulligan with the
-- dealt hand restored and must not reshuffle under it.
require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("phases")
require("movement")
require("engagement")
require("hud_compat")
require("combat")
require("endgame")
require("bidding")

local CARD = "Amulet of Vigor"

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

---@param n number
---@return string[]
local function ordered_deck(n)
    local deck = {}
    for i = 1, n do
        table.insert(deck, "Card_" .. i)
    end
    return deck
end

describe("S51 CA-37 opening shuffle", function()
    before_each(function()
        State.init()
        Events.reset()
        Combat.reset()
        State._decision_auto_resolver = function(d)
            if d.type == "mulligan" then
                return "keep"
            end
        end
        Bidding._die_roll_fn = nil
    end)

    it("shuffles the seat's deck exactly once, with its reason, BEFORE the first draw", function()
        State.players.player1.deck = ordered_deck(30)
        State.players.player1.hand = {}
        local log = {}
        local real_shuffle = Phases.shuffle_deck_if_synced
        local shuffle_args = {}
        Phases.shuffle_deck_if_synced = function(pk, why)
            table.insert(log, "shuffle")
            table.insert(shuffle_args, { pk = pk, why = why })
            return real_shuffle(pk, why)
        end
        local real_draw = Phases._draw_card
        Phases._draw_card = function(pk)
            table.insert(log, "draw")
            return real_draw(pk)
        end

        Bidding.start_mulligan("player1", function() end)

        assert.are.equal(1, #shuffle_args, "the opening shuffle must run exactly once")
        assert.are.equal("player1", shuffle_args[1].pk)
        assert.are.equal("[Setup] opening shuffle", shuffle_args[1].why)
        assert.are.equal("shuffle", log[1], "the shuffle must precede the first draw of the opening hand")
        assert.are.equal("draw", log[2])
        assert.are.equal(7, #State.players.player1.hand)
        assert.are.equal(23, #State.players.player1.deck)
    end)

    -- TA-3: the gate is the EMPTY HAND, not a full 30-card deck. A fresh start
    -- whose deck is short (here 26) must still be shuffled once; a gate of
    -- `#deck == 30` passes the 30-card case above and fails this one.
    it("shuffles a fresh start exactly once even when the deck is not 30 cards (26)", function()
        State.players.player1.deck = ordered_deck(26)
        State.players.player1.hand = {}
        local calls = 0
        local real_shuffle = Phases.shuffle_deck_if_synced
        Phases.shuffle_deck_if_synced = function(pk, why)
            calls = calls + 1
            return real_shuffle(pk, why)
        end

        Bidding.start_mulligan("player1", function() end)

        assert.are.equal(1, calls, "a fresh 26-card seat was not given its opening shuffle")
        assert.are.equal(7, #State.players.player1.hand)
        assert.are.equal(19, #State.players.player1.deck)
    end)

    it("does not shuffle on a resume (the hand is already dealt)", function()
        State.players.player1.deck = ordered_deck(23)
        State.players.player1.hand = { CARD, CARD, CARD, CARD, CARD, CARD, CARD }
        local calls = 0
        Phases.shuffle_deck_if_synced = function()
            calls = calls + 1
            return true
        end
        local logical_calls = 0
        Phases._shuffle_deck = function()
            logical_calls = logical_calls + 1
        end

        Bidding.start_mulligan("player1", function() end)

        assert.are.equal(0, calls, "a resumed seat was reshuffled under its restored hand")
        assert.are.equal(0, logical_calls)
        assert.are.equal(7, #State.players.player1.hand)
    end)

    -- F11: a resumed POST-MULLIGAN hand is smaller than 7 (bidding.lua's
    -- `_mulligan_round` resume note: the hand size IS the mulligan counter).
    -- A gate of `#player.hand < 7` passes the 7-card case above yet reshuffles
    -- this one under the restored hand.
    it("does not shuffle on a resume after a mulligan (a 6-card hand)", function()
        State.players.player1.deck = ordered_deck(24)
        State.players.player1.hand = { CARD, CARD, CARD, CARD, CARD, CARD }
        local calls = 0
        Phases.shuffle_deck_if_synced = function()
            calls = calls + 1
            return true
        end
        local logical_calls = 0
        Phases._shuffle_deck = function()
            logical_calls = logical_calls + 1
        end

        Bidding.start_mulligan("player1", function() end)

        assert.are.equal(0, calls, "a resumed post-mulligan seat was reshuffled under its restored hand")
        assert.are.equal(0, logical_calls)
        assert.are.equal(6, #State.players.player1.hand)
        assert.are.equal(24, #State.players.player1.deck)
    end)

    -- Stage2 cover: a resume after TWO mulligans (a 5-card hand). Same shape
    -- as the F11 6-card case above, one rung further down the ladder --
    -- `#player.hand == 0` must stay false here too, so neither the guarded
    -- nor the headless shuffle fires under the restored hand.
    it("does not shuffle on a resume after two mulligans (a 5-card hand)", function()
        State.players.player1.deck = ordered_deck(25)
        State.players.player1.hand = { CARD, CARD, CARD, CARD, CARD }
        local calls = 0
        Phases.shuffle_deck_if_synced = function()
            calls = calls + 1
            return true
        end
        local logical_calls = 0
        Phases._shuffle_deck = function()
            logical_calls = logical_calls + 1
        end

        Bidding.start_mulligan("player1", function() end)

        assert.are.equal(0, calls, "a resumed post-two-mulligan seat was reshuffled under its restored hand")
        assert.are.equal(0, logical_calls)
        assert.are.equal(5, #State.players.player1.hand)
        assert.are.equal(25, #State.players.player1.deck)
    end)

    -- F12: the synced Bridge arm on SUCCESS -- the physical shuffle runs once,
    -- and before the physical draw.
    it("with a synced deck box, shuffles through Bridge.shuffle_deck once, BEFORE Bridge.draw_cards", function()
        State.players.player1.deck = ordered_deck(30)
        State.players.player1.hand = {}
        local physical = ordered_deck(30)
        local log = {}
        local shuffles, draws = 0, 0
        _G.Bridge = {
            _resolve_deck = function()
                return { guid = "deck01" }
            end,
            deck_card_names = function()
                return physical
            end,
            shuffle_deck = function()
                shuffles = shuffles + 1
                table.insert(log, "shuffle")
            end,
            draw_cards = function()
                draws = draws + 1
                table.insert(log, "draw")
            end,
        }
        local lines = {}
        _G.printToAll = function(msg)
            table.insert(lines, tostring(msg))
        end
        local logical_calls = 0
        Phases._shuffle_deck = function()
            logical_calls = logical_calls + 1
        end

        Bidding.start_mulligan("player1", function() end)

        assert.are.equal(1, shuffles, "the synced arm must shuffle the deck box exactly once")
        assert.are.equal(1, draws)
        assert.are.equal("shuffle", log[1], "the physical shuffle must precede the physical draw")
        assert.are.equal("draw", log[2])
        assert.are.equal(0, logical_calls, "the synced arm must not fall to the headless shuffle")
        for _, l in ipairs(lines) do
            assert.is_falsy(l:find("SKIPPED", 1, true), "a synced deck was refused: " .. l)
        end
    end)

    it("refuses with a chat line and leaves the logical order untouched when the decks disagree", function()
        local deck = ordered_deck(30)
        local before = {}
        for i, c in ipairs(deck) do
            before[i] = c
        end
        State.players.player1.deck = deck
        State.players.player1.hand = {}

        -- A physical layer whose deck box disagrees with the engine as a
        -- multiset (one card swapped): the guarded shuffle must refuse.
        local physical = ordered_deck(30)
        physical[30] = "Some Other Card"
        local deck_at_draw
        local bridge_shuffles = 0
        _G.Bridge = {
            _resolve_deck = function()
                return { guid = "deck01" }
            end,
            deck_card_names = function()
                return physical
            end,
            shuffle_deck = function()
                bridge_shuffles = bridge_shuffles + 1
            end,
            draw_cards = function(pk)
                deck_at_draw = {}
                for i, c in ipairs(State.players[pk].deck) do
                    deck_at_draw[i] = c
                end
            end,
        }
        local lines = {}
        _G.printToAll = function(msg)
            table.insert(lines, tostring(msg))
        end
        local logical_calls = 0
        Phases._shuffle_deck = function()
            logical_calls = logical_calls + 1
        end

        Bidding.start_mulligan("player1", function() end)

        assert.are.equal(0, bridge_shuffles, "a disagreeing deck was shuffled through the resync")
        assert.are.equal(0, logical_calls, "a disagreeing deck was permuted logically")
        local found = false
        for _, l in ipairs(lines) do
            if l:find("[Setup] opening shuffle", 1, true) and l:find("SKIPPED", 1, true) then
                found = true
            end
        end
        assert.is_true(found, "no chat line reported the refused opening shuffle")
        assert.is_not_nil(deck_at_draw, "the opening hand was never drawn")
        assert.are.same(before, deck_at_draw)
        assert.are.same(before, State.players.player1.deck)
    end)
end)
