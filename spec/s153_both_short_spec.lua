-- S153: both seats short at the same Refresh (owner ruling 2026-11-20,
-- replaces R-S48-1).
--
-- When NEITHER player can complete the Refresh draw, the player with MORE
-- mastery wins; on EQUAL mastery the game is a DRAW. The rulebook and the FAQ
-- are silent on the case. One seat short alone is unchanged: that seat loses.
--
-- One rule, three sites (Phases' refresh pre-check, Endgame.check_immediate_loss,
-- Endgame.check_win_conditions), decided by ONE helper (Endgame.both_short_winner).
-- Every example below gives INITIATIVE to the seat the new rule makes LOSE, so
-- the old rule would have answered the other way.
--
-- Contract: a draw is State.game_result = { winner = "draw", reason = "empty_deck" },
-- on_game_over fires once with winner = "draw", Endgame.is_draw() reads it.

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
require("hud_compat")
require("bridge")
require("ui")
require("test_harness")
require("main")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S153 both seats short at the same Refresh", function()
    local lines, events

    local function count_lines(needle)
        local n = 0
        for _, l in ipairs(lines) do
            if l:find(needle, 1, true) then
                n = n + 1
            end
        end
        return n
    end

    before_each(function()
        State.init()
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        State._decision_auto_resolver = function(d)
            if d.type == "initiative_bid_challenger" then
                return "pass"
            end
            return nil
        end
        lines = {}
        _G.printToAll = function(msg)
            table.insert(lines, tostring(msg))
        end
        events = {}
        Events.on("on_game_over", function(data)
            table.insert(events, { winner = data.winner, reason = data.reason })
        end, { source_id = "s153_spy" })
        State.add_test_unit({ unit_id = "s153_p1", owner = "player1", position = { x = 0, y = 1, z = 0 } })
        State.add_test_unit({ unit_id = "s153_p2", owner = "player2", position = { x = 10, y = 1, z = 0 } })
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
    end)

    local function mastery(m1, m2)
        State.players.player1.mastery = m1
        State.players.player2.mastery = m2
    end

    local function both_flags()
        State.players.player1.deck_empty_loss = true
        State.players.player2.deck_empty_loss = true
    end

    -- =========================================================
    -- Site 1: Phases' refresh pre-check
    -- =========================================================
    describe("the refresh pre-check", function()
        before_each(function()
            State.current_phase = "end_phase"
            State.round = 3
            State.players.player1.deck = { "X" } -- one short of CARDS_DRAWN_PER_REFRESH
            State.players.player2.deck = {}
        end)

        it("more mastery wins although the other seat holds initiative", function()
            State.initiative = "player1"
            State.active_player = "player1"
            mastery(3, 5)

            Phases.advance()

            assert.are.equal("player2", State.game_result.winner)
            assert.are.equal("empty_deck", State.game_result.reason)
            assert.are.equal(1, #events)
            assert.are.equal("player2", events[1].winner)
            assert.is_false(Endgame.is_draw())
            assert.is_true(State.players.player1.deck_empty_loss)
            assert.is_true(State.players.player2.deck_empty_loss)
        end)

        it("player1 ahead wins with player2 on initiative", function()
            State.initiative = "player2"
            mastery(7, 2)

            Phases.advance()

            assert.are.equal("player1", State.game_result.winner)
            assert.are.equal(1, #events)
        end)

        it("equal mastery is a draw: one event, no 'wins!' line, a draw line naming the score", function()
            State.initiative = "player1"
            mastery(4, 4)

            Phases.advance()

            assert.are.equal("draw", State.game_result.winner)
            assert.are.equal("empty_deck", State.game_result.reason)
            assert.is_true(Endgame.is_draw())
            assert.are.equal("game_over", State.current_phase)
            assert.are.equal(1, #events)
            assert.are.equal("draw", events[1].winner)
            assert.are.equal("empty_deck", events[1].reason)
            assert.are.equal(0, count_lines("wins!"))
            assert.are.equal(1, count_lines("The game is a draw: both decks ran out on equal mastery (4-4)."))
            assert.is_nil(State.pending_decision, "the bid was never raised")
        end)

        it("one seat short alone is unchanged: that seat loses, whatever the mastery", function()
            State.players.player1.deck = {}
            State.players.player2.deck = { "A", "B", "C", "D" }
            State.initiative = "player1"
            mastery(9, 0)

            Phases.advance()

            assert.are.equal("player2", State.game_result.winner)
            assert.are.equal(1, #events)
            assert.is_false(Endgame.is_draw())
        end)
    end)

    -- =========================================================
    -- Site 2: Endgame.check_immediate_loss
    -- =========================================================
    describe("check_immediate_loss with both flags", function()
        before_each(function()
            State.current_phase = "action"
            both_flags()
        end)

        it("more mastery wins although the other seat holds initiative", function()
            State.initiative = "player2"
            State.active_player = "player2"
            mastery(6, 1)

            Endgame.check_immediate_loss()

            assert.are.equal("player1", State.game_result.winner)
            assert.are.equal(1, #events)
        end)

        it("equal mastery is a draw", function()
            State.initiative = "player2"
            mastery(0, 0)

            Endgame.check_immediate_loss()

            assert.is_true(Endgame.is_draw())
            assert.are.equal(1, #events)
            assert.are.equal("draw", events[1].winner)
            assert.are.equal(1, count_lines("equal mastery (0-0)"))
        end)

        it("one flag alone: that seat loses, whatever the mastery", function()
            State.players.player2.deck_empty_loss = false
            mastery(9, 0)

            Endgame.check_immediate_loss()

            assert.are.equal("player2", State.game_result.winner)
        end)
    end)

    -- =========================================================
    -- Site 3: Endgame.check_win_conditions
    -- =========================================================
    describe("check_win_conditions with both flags", function()
        before_each(function()
            both_flags()
        end)

        it("more mastery wins although the other seat holds initiative", function()
            State.initiative = "player1"
            mastery(2, 3)

            local r = Endgame.check_win_conditions()

            assert.are.equal("player2", r.winner)
            assert.are.equal("empty_deck", r.reason)
        end)

        it("equal mastery: a draw result, and declaring it ends the game as a draw", function()
            State.initiative = "player1"
            mastery(5, 5)

            local r = Endgame.check_win_conditions()

            assert.are.equal("draw", r.winner)
            assert.are.equal("empty_deck", r.reason)
            -- Its callers (process_end_phase et al.) hand the result to declare_winner.
            Endgame.declare_winner(r.winner, r.reason)
            assert.is_true(Endgame.is_draw())
            assert.are.equal(1, #events)
            assert.are.equal(0, count_lines("wins!"))
        end)
    end)

    describe("the one helper", function()
        it("answers from mastery alone", function()
            State.initiative = "player1"
            mastery(1, 2)
            assert.are.equal("player2", Endgame.both_short_winner())
            mastery(2, 1)
            State.initiative = "player2"
            assert.are.equal("player1", Endgame.both_short_winner())
            mastery(3, 3)
            assert.are.equal("draw", Endgame.both_short_winner())
        end)
    end)

    describe("declare_draw", function()
        it("is idempotent, and a draw is not overwritten by a later winner", function()
            State.current_phase = "action"
            Endgame.declare_draw("empty_deck")
            Endgame.declare_draw("empty_deck")
            Endgame.declare_winner("player1", "mastery")

            assert.are.equal("draw", State.game_result.winner)
            assert.are.equal("empty_deck", State.game_result.reason)
            assert.are.equal(1, #events)
            assert.is_true(Endgame.is_draw())
        end)

        it("a game with no result is not a draw", function()
            assert.is_false(Endgame.is_draw())
        end)
    end)

    -- =========================================================
    -- The readers: overlay, HUD strip, save/load
    -- =========================================================
    describe("the readers", function()
        local writes

        local function last(id, attr)
            local found = nil
            for _, w in ipairs(writes) do
                if w.id == id and w.attr == attr then
                    found = w.value
                end
            end
            return found
        end

        before_each(function()
            writes = {}
            _G.UI.setAttribute = function(id, attr, value)
                table.insert(writes, { id = id, attr = attr, value = value })
            end
        end)

        it("the game-over overlay names a draw, not 'Player 2 Wins!'", function()
            mastery(4, 4)
            both_flags()
            State.game_result = { winner = "draw", reason = "empty_deck" }
            State.current_phase = "game_over"

            UI_Decision.show_game_over("draw", "empty_deck")

            assert.are.equal("Draw!", last("gameOverWinner", "text"))
            local reason = last("gameOverReason", "text")
            assert.is_truthy(reason:find("equal mastery (4-4)", 1, true), reason)
            assert.are.equal("true", last("gameOverOverlay", "active"))
            assert.are.equal("Draw", last("engineActivePlayer", "text"))
        end)

        it("a both-short mastery win says why, not 'Opponent's deck is empty'", function()
            mastery(3, 6)
            both_flags()
            State.game_result = { winner = "player2", reason = "empty_deck" }
            State.current_phase = "game_over"

            UI_Decision.show_game_over("player2", "empty_deck")

            assert.are.equal("Player 2 Wins!", last("gameOverWinner", "text"))
            local reason = last("gameOverReason", "text")
            assert.is_truthy(reason:find("more mastery (6-3)", 1, true), reason)
        end)

        it("a one-seat deck-out keeps its reason text", function()
            State.players.player1.deck_empty_loss = true
            State.game_result = { winner = "player2", reason = "empty_deck" }
            State.current_phase = "game_over"

            UI_Decision.show_game_over("player2", "empty_deck")

            assert.are.equal("Opponent's deck is empty", last("gameOverReason", "text"))
        end)

        it("save -> load keeps the draw, and the reloaded HUD strip reads Draw", function()
            mastery(2, 2)
            State.current_phase = "action"
            Endgame.declare_draw("empty_deck")
            local saved = State.serialize()

            State.init()
            assert.is_nil(State.game_result, "PRECONDITION: init cleared the result")
            State.deserialize(saved)

            assert.is_true(Endgame.is_draw())
            assert.are.equal("empty_deck", State.game_result.reason)
            writes = {}
            UI_Engine.update()
            assert.are.equal("Draw", last("engineActivePlayer", "text"))
        end)
    end)
end)

-- =========================================================
-- The headless harness (scripts/bot_match/)
-- =========================================================
describe("S153 the headless harness", function()
    local Game = dofile("scripts/bot_match/game.lua")
    Game.load_engine(".")

    it("reports a draw as a draw: no winner, so neither seat is counted", function()
        local outcome, winner = Game.outcome_of({ winner = "draw", reason = "empty_deck" })
        assert.are.equal("draw", outcome)
        assert.is_nil(winner)
        outcome, winner = Game.outcome_of({ winner = "player2", reason = "empty_deck" })
        assert.are.equal("win", outcome)
        assert.are.equal("player2", winner)
    end)

    it("the fake world lets a missing deck object take the Warding Insight bottom placement", function()
        _tts_mock.snapshot()
        local ok, err = pcall(function()
            Game.World.install({ husks = false })
            local real_resolve = Bridge._resolve_deck
            Bridge._resolve_deck = function()
                return nil
            end
            assert.is_true(Bridge.move_deck_top_to_bottom("player1") == true, "no deck object: the reorder counts")
            Bridge._resolve_deck = real_resolve
        end)
        _tts_mock.restore()
        assert(ok, err)
    end)

    -- Playtest fix round (2026-12-09, item H): Necrophage's "the physical card ... was not found in the discard"
    -- line and its table check came from this world having no card objects at all.
    it("the fake world counts a discard-to-banish move as done when no card object exists", function()
        _tts_mock.snapshot()
        local ok, err = pcall(function()
            Game.World.install({ husks = false })
            assert.is_true(
                Bridge.move_card_from_discard_to_banish("player1", "Abyssal Hybrid") == true,
                "no card object on this table: nothing physical to mirror"
            )
        end)
        _tts_mock.restore()
        assert(ok, err)
    end)

    it("the relic card's headless-only lines are marked for the console; an ordinary line is not", function()
        local carrier = "[Combat] Carrier u1 left play (defeat) with relic Everlasting Heart but no card GUID recorded"
        assert.is_true(Game.World.headless_only(carrier))
        assert.is_true(Game.World.headless_only("Everkeep Reliquary could not be moved under Red's card. Move it."))
        assert.is_false(Game.World.headless_only("Red casts Healing Light."))
    end)
end)
