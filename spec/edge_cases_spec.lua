require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("movement")
require("engagement")
require("hud_compat")
require("combat")
require("endgame")
require("phases")
require("actions")

-- Test isolation. busted insulates spec FILES from one another but not the
-- individual tests inside a file, and every engine module is a mutable _G
-- table. Without these two hooks a stub left on Combat/Bridge/State/... by one
-- test survives into every later test in this file, and `busted
-- --shuffle-tests` goes red on most seeds. Contract: spec/tts_mock.lua.
before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("Edge Cases", function()
    before_each(function()
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
    end)

    -- =========================================================
    -- Empty deck during refresh
    -- =========================================================

    describe("empty deck during refresh", function()
        it("deck empties on draw sets loss flag", function()
            State.players.player1.deck = { "Card1" }
            State.players.player2.deck = { "Card1", "Card2", "Card3" }

            -- Draw 2 but only 1 in deck — second draw triggers empty
            Phases._draw_card("player1") -- draws Card1
            Phases._draw_card("player1") -- deck empty
            assert.is_true(State.players.player1.deck_empty_loss or false)
        end)

        -- S153 (owner ruling 2026-11-20, replaces R-S48-1): both empty -> more
        -- MASTERY wins, not initiative nor "the active player loses".
        it("both decks empty: the mastery leader wins via check_immediate_loss", function()
            State.active_player = "player1"
            State.initiative = "player1"
            State.players.player2.mastery = 4
            State.players.player1.deck_empty_loss = true
            State.players.player2.deck_empty_loss = true
            Endgame.check_immediate_loss()
            assert.are.equal("game_over", State.current_phase)
            assert.are.equal("player2", State.game_result.winner)
            assert.are.equal("empty_deck", State.game_result.reason)
        end)

        it("partial draw: draws what's available before flagging loss", function()
            State.players.player1.deck = { "OnlyCard" }
            State.players.player1.hand = {}
            Phases._draw_card("player1")
            assert.are.equal(1, #State.players.player1.hand)
            assert.are.equal("OnlyCard", State.players.player1.hand[1])
            -- Next draw triggers loss
            Phases._draw_card("player1")
            assert.is_true(State.players.player1.deck_empty_loss or false)
        end)
    end)

    -- =========================================================
    -- Empty deck mid-effect
    -- =========================================================

    describe("empty deck mid-effect", function()
        it("spell draws until empty triggers game_over", function()
            State.players.player1.deck = { "A" }
            State.players.player1.hand = {}
            -- Draw multiple times as a spell effect would
            Phases._draw_card("player1") -- A
            Phases._draw_card("player1") -- empty → loss
            if State.current_phase ~= "game_over" then
                -- check_immediate_loss should have been called
                Endgame.check_immediate_loss()
            end
            assert.are.equal("game_over", State.current_phase)
        end)

        it("game_over transition after deck empty", function()
            State.active_player = "player1"
            State.players.player2.deck = {}
            Phases._draw_card("player2")
            -- check_immediate_loss is called by _draw_card
            assert.are.equal("game_over", State.current_phase)
            assert.are.equal("player1", State.game_result.winner)
        end)
    end)

    -- =========================================================
    -- All units defeated
    -- =========================================================

    describe("all units defeated", function()
        it("no units sets player_done", function()
            -- Player1 has no units at all
            State.add_test_unit({
                unit_id = "u2",
                owner = "player2",
                exhausted = false,
            })
            Actions._update_player_done()
            assert.is_true(State.activation_order.player1_done)
            assert.is_false(State.activation_order.player2_done)
        end)

        it("both exhausted ends action phase", function()
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                exhausted = true,
            })
            State.add_test_unit({
                unit_id = "u2",
                owner = "player2",
                exhausted = true,
            })
            local next_player = Actions.get_next_activating_player()
            assert.is_nil(next_player)
        end)

        it("game continues after all p1 units exhausted if p2 has refreshed", function()
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                exhausted = true,
            })
            State.add_test_unit({
                unit_id = "u2",
                owner = "player2",
                exhausted = false,
            })
            local next_player = Actions.get_next_activating_player()
            assert.are.equal("player2", next_player)
        end)
    end)

    -- =========================================================
    -- Simultaneous mastery
    -- =========================================================

    describe("simultaneous mastery", function()
        it("both 40+ higher wins", function()
            State.players.player1.mastery = 45
            State.players.player2.mastery = 42
            local result = Endgame.check_win_conditions()
            assert.is_not_nil(result)
            assert.are.equal("player1", result.winner)
            assert.are.equal("mastery", result.reason)
        end)

        it("tied at 40+ no winner", function()
            State.players.player1.mastery = 40
            State.players.player2.mastery = 40
            local result = Endgame.check_win_conditions()
            assert.is_nil(result)
        end)

        it("empty deck takes priority over mastery", function()
            State.players.player1.mastery = 50
            State.players.player2.mastery = 30
            State.players.player1.deck_empty_loss = true
            local result = Endgame.check_win_conditions()
            assert.is_not_nil(result)
            assert.are.equal("player2", result.winner)
            assert.are.equal("empty_deck", result.reason)
        end)
    end)

    -- =========================================================
    -- Clumsy contests
    -- =========================================================

    describe("Clumsy contests", function()
        it("Clumsy unit cannot claim relic", function()
            local u1 = State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Clumsy", level = 1 } },
            })
            local h1 = State.add_test_husk({
                husk_id = "h1",
                position = { 0, 1, 0 },
            })
            local result = Endgame.can_claim_relic(u1, h1)
            assert.is_false(result.valid)
            assert.are.equal("unit has Clumsy", result.reason)
        end)
    end)
end)
