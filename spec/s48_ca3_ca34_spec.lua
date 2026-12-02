-- S48 -- CA-3 + CA-34: game over closes the flow (contract G11).
--
-- `Endgame.declare_winner` used to set `State.game_result` + `current_phase =
-- "game_over"`, fire the overlay, and nothing else reacted. The refresh
-- deck-out (CA-34) kept drawing for the other player and raised the initiative
-- bid beside the overlay; a mid-action deck-out (CA-3) left the activation, the
-- decision slot, the queue and the undo snapshot live, so the HUD's buttons
-- still acted on a game that had ended and `_prompt_activate` could be
-- re-raised forever by a caller that answers decisions directly (a bot).
--
-- G11: after `State.game_result` is set there is no pending decision, no live
-- activation, no queued entry, and every raise is refused silently. A bot's
-- terminal on both channels is `State.game_result`.
--
-- R-S48-1 (user, 2026-09-27) was: when BOTH players cannot complete the refresh
-- draw, the INITIATIVE HOLDER wins. S153 (owner ruling 2026-11-20) replaced it:
-- more MASTERY wins, equal mastery is a draw (spec/s153_both_short_spec.lua).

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

local function reset_all()
    State.init()
    Events.reset()
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    if Templates and Templates.reset then
        Templates.reset()
    end
    if Terrain and Terrain.reset then
        Terrain.reset()
    end
    if Spells and Spells.reset then
        Spells.reset()
    end
    if SpellsSwift and SpellsSwift.reset then
        SpellsSwift.reset()
    end
    if APSkills and APSkills.reset then
        APSkills.reset()
    end
    if Legacies and Legacies.reset then
        Legacies.reset()
    end
    if ResolutionStack and ResolutionStack.reset then
        ResolutionStack.reset()
    end
    State._decision_auto_resolver = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    Phases._action_mode = nil
    Phases._move_continuation = nil
    Actions._saved_activation = nil
    if Phases.reset_reprompt_bounds then
        Phases.reset_reprompt_bounds()
    end
end

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S48 game over closes the flow", function()
    local lines
    local game_over_events

    ---One unit per seat so `Actions.get_next_activating_player` has somewhere to go.
    local function seed_board()
        State.add_test_unit({ unit_id = "s48_p1", owner = "player1", position = { x = 0, y = 1, z = 0 } })
        State.add_test_unit({ unit_id = "s48_p2", owner = "player2", position = { x = 10, y = 1, z = 0 } })
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
    end

    local function count_lines(pattern)
        local n = 0
        for _, l in ipairs(lines) do
            if l:find(pattern) then
                n = n + 1
            end
        end
        return n
    end

    before_each(function()
        reset_all()
        lines = {}
        _G.printToAll = function(msg)
            table.insert(lines, tostring(msg))
        end
        game_over_events = {}
        Events.on("on_game_over", function(data)
            table.insert(game_over_events, {
                winner = data.winner,
                reason = data.reason,
                activation_at_fire = State.current_activation,
                pending_at_fire = State.pending_decision,
            })
        end, { source_id = "s48_spy" })
    end)

    -- =========================================================
    -- CA-34: the refresh door
    -- =========================================================
    describe("CA-34 refresh deck-out", function()
        local asks
        local phase_changes

        before_each(function()
            seed_board()
            State.current_phase = "end_phase"
            State.round = 1
            asks = {}
            State._decision_auto_resolver = function(d)
                asks[d.type] = (asks[d.type] or 0) + 1
                if d.type == "initiative_bid_challenger" then
                    return "pass"
                end
                return nil
            end
            phase_changes = {}
            Events.on("on_phase_change", function(old, new)
                table.insert(phase_changes, { old, new })
            end, { source_id = "s48_phase_spy" })
        end)

        it("a player who cannot draw loses ONCE; the bid is never raised and the other seat never draws", function()
            State.players.player1.deck = {}
            State.players.player2.deck = { "A", "B", "C", "D" }
            State.players.player2.hand = { "H" }
            State.initiative = "player1"
            State.active_player = "player2" -- stale, as it is at refresh

            local new_phase = Phases.advance()

            assert.are.equal("game_over", new_phase)
            assert.are.equal(1, #game_over_events, "on_game_over fired exactly once")
            assert.are.equal("player2", State.game_result.winner)
            assert.are.equal("empty_deck", State.game_result.reason)
            assert.is_nil(asks["initiative_bid_challenger"], "the initiative bid was never raised")
            assert.is_nil(State.pending_decision)
            assert.are.same({ "H" }, State.players.player2.hand, "player2 did not draw after player1 lost")
            assert.are.same({ "A", "B", "C", "D" }, State.players.player2.deck)
            assert.are.equal(0, count_lines("^%[State%]"), "no refusal beacon: nothing tried to raise")
            -- S49 (CA-4): the transition is announced BEFORE the refresh runs,
            -- with the phase actually entered. Game over is announced by
            -- on_game_over alone, as on every other declare_winner path.
            assert.are.same({ { "end_phase", "refresh" } }, phase_changes)
        end)

        it("both decks short: the mastery leader wins (S153), both flags set, one event", function()
            State.players.player1.deck = { "X" } -- one short of CARDS_DRAWN_PER_REFRESH
            State.players.player2.deck = {}
            State.initiative = "player2"
            -- S153: mastery decides now, not initiative; player1 leads.
            State.players.player1.mastery = 2
            State.active_player = "player2"

            Phases.advance()

            assert.are.equal(1, #game_over_events)
            assert.are.equal("player1", State.game_result.winner, "the mastery leader wins")
            assert.are.equal("empty_deck", State.game_result.reason)
            assert.is_true(State.players.player1.deck_empty_loss)
            assert.is_true(State.players.player2.deck_empty_loss)
            assert.is_nil(asks["initiative_bid_challenger"])
            assert.is_nil(State.pending_decision)
        end)

        it("Phases.advance on an ended game returns game_over and fires no phase change", function()
            Endgame.declare_winner("player1", "mastery")
            local round0 = State.round
            phase_changes = {}

            assert.are.equal("game_over", Phases.advance())
            assert.are.same({}, phase_changes)
            assert.are.equal(round0, State.round)
            assert.are.equal("game_over", State.current_phase)
        end)

        it("the no-Bridge fallback loop stops at the first empty draw too", function()
            State.players.player1.deck = {}
            State.players.player2.deck = { "A", "B", "C", "D" }
            State.initiative = "player1"
            local calls = {}
            local real = Phases._draw_card
            Phases._draw_card = function(pk)
                calls[pk] = (calls[pk] or 0) + 1
                return real(pk)
            end
            Bridge.draw_cards = nil -- the `if Bridge and Bridge.draw_cards` arm falls through

            Phases.advance()

            assert.are.equal(1, calls.player1, "one draw declared the loss; the loop stopped")
            assert.is_nil(calls.player2, "player2 never drew")
            assert.are.equal(1, #game_over_events)
        end)

        it("Bridge.draw_cards stops at the first empty draw", function()
            State.current_phase = "action"
            State.players.player1.deck = {}
            local calls = 0
            local real = Phases._draw_card
            Phases._draw_card = function(pk)
                calls = calls + 1
                return real(pk)
            end

            Bridge.draw_cards("player1", 3)

            assert.are.equal(1, calls)
        end)
    end)

    describe("S153 (was R-S48-1) is ONE rule at every both-empty site", function()
        it("check_immediate_loss with both flags: the mastery leader wins", function()
            State.current_phase = "action"
            State.initiative = "player1"
            State.players.player2.mastery = 1 -- S153: mastery decides, not initiative
            State.active_player = "player2"
            State.players.player1.deck_empty_loss = true
            State.players.player2.deck_empty_loss = true

            Endgame.check_immediate_loss()

            assert.are.equal("player2", State.game_result.winner)
            assert.are.equal(1, #game_over_events)
        end)

        it("check_win_conditions with both flags: the mastery leader wins", function()
            State.initiative = "player1"
            State.players.player2.mastery = 1 -- S153: mastery decides, not initiative
            State.active_player = "player2"
            State.players.player1.deck_empty_loss = true
            State.players.player2.deck_empty_loss = true

            local result = Endgame.check_win_conditions()

            assert.are.equal("player2", result.winner)
            assert.are.equal("empty_deck", result.reason)
        end)
    end)

    describe("declare_winner", function()
        it("is idempotent: one result, one event, one chat line", function()
            State.current_phase = "action"
            Endgame.declare_winner("player1", "empty_deck")
            Endgame.declare_winner("player2", "mastery")

            assert.are.equal("player1", State.game_result.winner)
            assert.are.equal("empty_deck", State.game_result.reason)
            assert.are.equal(1, #game_over_events)
            assert.are.equal(1, count_lines("wins!"))
        end)
    end)

    -- =========================================================
    -- CA-3: the mid-action door
    -- =========================================================
    describe("CA-3 mid-action deck-out", function()
        local refused, answered, hidden_range, cleared_buttons

        before_each(function()
            seed_board()
            State.current_phase = "action"
            State.active_player = "player1"
            State.initiative = "player1"
            Actions.begin_activation("s48_p1")
            assert.is_not_nil(State.current_activation, "PRECONDITION: the activation began")

            refused, answered = 0, 0
            State.set_pending_decision({
                type = "s48_live",
                player_key = "player1",
                callback = function() end,
            })
            State.enqueue_decision({
                type = "s48_queued",
                player_key = "player1",
                callback = function()
                    answered = answered + 1
                end,
                on_refused = function()
                    refused = refused + 1
                end,
            })
            assert.are.equal("s48_live", State.pending_decision.type, "PRECONDITION: the slot is live")
            assert.are.equal(1, #State._decision_queue, "PRECONDITION: one entry queued behind it")

            Phases._action_mode = "move"
            Phases._move_continuation = function() end
            Phases._pending_position_spell = { marker = nil }
            Actions._saved_activation = { unit_id = "s48_p1" }
            State.push_undo()
            assert.is_true(State.undo_available, "PRECONDITION: an undo snapshot exists")

            hidden_range, cleared_buttons = 0, 0
            Bridge.hide_movement_range = function()
                hidden_range = hidden_range + 1
            end
            Bridge.clear_unit_buttons = function()
                cleared_buttons = cleared_buttons + 1
            end
        end)

        local function deck_out_player1()
            State.players.player1.deck = { "Only" }
            Phases.draw_card("player1")
            Phases.draw_card("player1")
            assert.is_not_nil(State.game_result, "PRECONDITION: the second draw ended the game")
        end

        it("closes the activation, the slot, the queue and the undo, before the event fires", function()
            deck_out_player1()

            assert.are.equal("player2", State.game_result.winner)
            assert.is_nil(State.current_activation)
            assert.is_nil(State.pending_decision)
            assert.are.same({}, State._decision_queue)
            assert.is_false(State.undo_available)
            assert.is_nil(State.undo_snapshot)
            assert.are.same({}, State.end_of_activation_grants)
            assert.is_nil(Phases._action_mode)
            assert.is_nil(Phases._move_continuation)
            assert.is_nil(Phases._pending_position_spell)
            assert.is_nil(Actions._saved_activation)
            assert.are.equal(0, refused, "the queued entry was dropped silently: no on_refused")
            assert.are.equal(0, answered)
            assert.are.equal(1, #game_over_events)
            assert.is_nil(game_over_events[1].activation_at_fire, "the flow was closed BEFORE on_game_over")
            assert.is_nil(game_over_events[1].pending_at_fire)
            assert.is_true(hidden_range >= 1)
            assert.is_true(cleared_buttons >= 1)
        end)

        it("_prompt_activate raises nothing and paints nothing after the result", function()
            deck_out_player1()
            local painted = 0
            Bridge.show_activate_buttons = function()
                painted = painted + 1
            end
            -- player2's unit is NOT exhausted, so without the gate this seat
            -- gets a real picker painted (player1's own unit is exhausted by
            -- its activation, and the empty-list branch hands off instead).
            assert.is_false(State.units.s48_p2.exhausted, "PRECONDITION: player2 has an activatable unit")

            Phases._prompt_activate("player2")

            assert.is_nil(State.pending_decision)
            assert.are.same({}, State._decision_queue)
            assert.are.equal(0, painted, "no activate buttons were painted")
        end)

        it("_action_activate refuses silently after the result: no 'Cannot activate' line, no re-prompt", function()
            deck_out_player1()
            State.units.s48_p1.exhausted = false
            lines = {}
            local painted = 0
            Bridge.show_activate_buttons = function()
                painted = painted + 1
            end

            Phases._action_activate("player2", "s48_p2")

            assert.is_nil(State.pending_decision)
            assert.is_nil(State.current_activation)
            assert.are.equal(0, count_lines("Cannot activate"), "the refusal branch never ran")
            assert.are.equal(0, painted)
        end)

        it("_action_after_activation leaves the seat where it was", function()
            deck_out_player1()
            State.active_player = "player1"

            Phases._action_after_activation("player1")

            assert.are.equal("player1", State.active_player)
            assert.are.equal("game_over", State.current_phase)
            assert.is_nil(State.pending_decision)
        end)

        it("_action_execute prints nothing and releases the spell drop after the result", function()
            deck_out_player1()
            lines = {}
            local released = 0
            Bridge.release_spell_drop = function()
                released = released + 1
            end

            Phases._action_execute({ action = "end" })

            assert.are.same({}, lines)
            assert.are.equal(1, released)
            assert.is_nil(State.pending_decision)
        end)

        it("Chaotic Bargain's even roll on a one-card deck ends the game cleanly", function()
            -- Undo the shared before_each's slot occupancy: a real cast runs
            -- with the slot free (the walk already answered).
            State.clear_pending_decision()
            State._decision_queue = {}
            table.insert(State.players.player1.hand, "Chaotic Bargain")
            State.players.player1.echo = 10
            State.players.player1.deck = { "Only" }

            local res = Spells.play_spell("player1", "Chaotic Bargain", { 2 })

            assert.is_true(res ~= nil and res.valid == true, "PRECONDITION: the cast was accepted")
            assert.are.equal("player2", State.game_result.winner)
            assert.is_nil(State.current_activation)
            assert.is_nil(State.pending_decision)
            assert.are.same({}, State._decision_queue)
        end)
    end)

    -- =========================================================
    -- The decision channel
    -- =========================================================
    describe("the decision channel after a result", function()
        it("refuses set_pending_decision and enqueue_decision with ONE beacon, and State.init re-arms it", function()
            State.current_phase = "action"
            Endgame.declare_winner("player1", "mastery")
            local resolver_calls = 0
            State._decision_auto_resolver = function()
                resolver_calls = resolver_calls + 1
                return "x"
            end
            local answered = 0
            local function cb()
                answered = answered + 1
            end
            lines = {}

            State.set_pending_decision({ type = "s48_a", callback = cb })
            State.enqueue_decision({ type = "s48_b", callback = cb })
            State.set_pending_decision({ type = "s48_c", callback = cb })

            assert.is_nil(State.pending_decision)
            assert.are.same({}, State._decision_queue)
            assert.are.equal(0, resolver_calls)
            assert.are.equal(0, answered)
            assert.are.equal(1, count_lines("^%[State%] decision s48_a refused: game over"))
            assert.are.equal(1, count_lines("refused: game over"), "one beacon across three refusals")

            State.init()
            Endgame.declare_winner("player2", "mastery")
            State.set_pending_decision({ type = "s48_d", callback = cb })

            assert.is_nil(State.pending_decision)
            assert.are.equal(1, count_lines("^%[State%] decision s48_d refused: game over"), "re-armed by init")
        end)

        it("clear_decision_residue re-arms the beacon too", function()
            State.current_phase = "action"
            Endgame.declare_winner("player1", "mastery")
            State.set_pending_decision({ type = "s48_a", callback = function() end })
            TestRunner.clear_decision_residue()
            Endgame.declare_winner("player1", "mastery")
            lines = {}

            State.set_pending_decision({ type = "s48_e", callback = function() end })

            assert.are.equal(1, count_lines("^%[State%] decision s48_e refused: game over"))
        end)
    end)

    -- =========================================================
    -- The overlay
    -- =========================================================
    describe("UI_Decision.show_game_over", function()
        it("hides the prompt and the action panels, darkens the bid zones, and paints the strip last", function()
            local writes = {}
            _G.UI.setAttribute = function(id, attr, value)
                table.insert(writes, { id = id, attr = attr, value = value })
            end
            local dark = {}
            Bridge.highlight_bid_zone = function(pk, active)
                table.insert(dark, { pk = pk, active = active })
            end
            State.current_phase = "game_over"

            UI_Decision.show_game_over("player1", "empty_deck")

            local function last(id, attr)
                local found, at = nil, nil
                for i, w in ipairs(writes) do
                    if w.id == id and w.attr == attr then
                        found, at = w.value, i
                    end
                end
                return found, at
            end
            assert.are.equal("false", last("enginePrompt", "active"))
            assert.are.equal("false", last("engineSkills", "active"))
            assert.are.equal("false", last("engineActiveRelics", "active"))
            assert.are.equal("false", last("engineLegacies", "active"))
            local overlay, overlay_at = last("gameOverOverlay", "active")
            assert.are.equal("true", overlay)
            local strip, strip_at = last("enginePhase", "text")
            assert.are.equal("Phase: GAME OVER", strip)
            assert.is_true(strip_at > overlay_at, "the HUD strip is painted after the overlay")
            assert.are.same({
                { pk = "player1", active = false },
                { pk = "player2", active = false },
            }, dark)
        end)
    end)

    -- =========================================================
    -- The harness
    -- =========================================================
    describe("TestRunner._execute", function()
        it("runs a scenario with no inherited result and gives the result back after", function()
            State.game_result = { winner = "player1", reason = "mastery" }
            local seen = "unset"

            local r = TestRunner._execute("s48_inherit", function()
                seen = State.game_result
            end)

            assert.is_true(r.passed)
            assert.is_nil(seen, "the scenario body saw no result")
            assert.are.equal("player1", State.game_result.winner)
        end)

        it("does not leak a result a scenario produced", function()
            State.game_result = nil

            TestRunner._execute("s48_leak", function()
                State.game_result = { winner = "player2", reason = "empty_deck" }
            end)

            assert.is_nil(State.game_result)
        end)
    end)
end)
