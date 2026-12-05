-- S49 -- CA-4 + CA-5 + the game-over seat badge.
--
-- CA-4: `Phases.advance` used to mutate `State.current_phase`, run
-- `Phases._do_refresh()` INSIDE the two refresh branches, and only then fire
-- `on_phase_change(old, State.current_phase)` -- re-reading the field. When the
-- initiative bid resolves inline (`State._decision_auto_resolver`: the harness
-- hook, and the obvious shape for a bot that answers in the same frame) the
-- nested advance runs refresh -> deploy FIRST and fires ("refresh","deploy");
-- the outer call then fires ("end_phase","deploy") and the priority-1 deploy
-- entry listener runs `_prompt_deploy_order` a SECOND time, rebuilding
-- `State.deploy_state` and discarding staged cards already paid for. Measured
-- shape before the fix: { {"refresh","deploy"}, {"end_phase","deploy"} }, two
-- `deploy_order` raises, two `start_deploy_phase` calls.
--
-- The fix fires the event BEFORE the phase's own automation runs, with the
-- phase just entered, so each transition announces itself once and in order.
--
-- CA-5: `Setup.reset_for_new_game` calls `State.init()`, which clears
-- `State.bot_players`. The roster is a SESSION property (who is driving a
-- seat, not what the game is), so the reset must carry it across -- otherwise
-- game 2 in the same VM gets RP-9 back: the first prompt routed to the bot
-- seat reseats the human as the bot and shows them its hand. `State.init`
-- alone still clears it (a fresh VM has no session yet) -- pinned in
-- spec/s35_prestage3_spec.lua.
--
-- Badge: the HUD strip painted `P<n> Turn` from `State.active_player` even at
-- game over. With a result it now reads `P<n> Wins` in the winner's colour.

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
require("test_harness")
require("main")

-- The module-load bus, captured ONCE after every require. The CA-4 examples
-- need the real priority-1 deploy entry listener (`phases_deploy_start`) on the
-- bus -- it is the listener the defect re-triggers -- so they restore this
-- snapshot rather than calling `Events.reset()` the way s48's spec does.
local PRISTINE_EVENTS = Events.snapshot()

local function reset_all()
    State.init()
    Events.restore(PRISTINE_EVENTS)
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

describe("S49 CA-4: on_phase_change fires once per transition, in order, before the phase's automation", function()
    local phase_changes
    local raises
    local starts
    local first_deploy_state

    before_each(function()
        reset_all()
        _G.printToAll = function() end
        State.add_test_unit({ unit_id = "s49_p1", owner = "player1", position = { x = 0, y = 1, z = 0 } })
        State.add_test_unit({ unit_id = "s49_p2", owner = "player2", position = { x = 10, y = 1, z = 0 } })
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        State.initiative = "player1"
        State.active_player = "player2" -- stale, as it is at refresh
        State.players.player1.deck = { "A", "B", "C", "D" }
        State.players.player2.deck = { "E", "F", "G", "H" }

        phase_changes = {}
        Events.on("on_phase_change", function(old, new)
            table.insert(phase_changes, { old, new })
        end, { source_id = "s49_phase_spy" })

        -- The inline channel: the bid is passed in the same frame, the deploy
        -- order is answered in the same frame. Everything else is left to its
        -- callback's own default.
        raises = {}
        State._decision_auto_resolver = function(d)
            raises[d.type] = (raises[d.type] or 0) + 1
            if d.type == "initiative_bid_challenger" then
                return "pass"
            elseif d.type == "deploy_order" then
                return { first = "player1" }
            end
            return nil
        end

        -- Count the deploy-state builds and keep the FIRST table built, so a
        -- second build (which replaces it wholesale) is visible by identity.
        starts = 0
        first_deploy_state = nil
        local real_start = Phases.start_deploy_phase
        Phases.start_deploy_phase = function(first)
            starts = starts + 1
            real_start(first)
            if starts == 1 then
                first_deploy_state = State.deploy_state
            end
        end
        -- TEST STUB: the flow is cut after deploy_state is built. Staging is
        -- not under test here, and on the inline channel it would otherwise
        -- cascade through deploy_select / deploy_equip with no answers.
        Phases._prompt_deploy_stage = function() end
    end)

    it("end_phase -> refresh -> deploy: two transitions, announced in order, one deploy entry", function()
        State.current_phase = "end_phase"
        State.round = 1

        local new_phase = Phases.advance()

        assert.are.equal("deploy", new_phase, "advance returns the phase actually reached")
        assert.are.equal("deploy", State.current_phase)
        assert.are.equal(2, State.round)
        assert.are.same({ { "end_phase", "refresh" }, { "refresh", "deploy" } }, phase_changes)
        assert.are.equal(1, raises.initiative_bid_challenger, "the bid was raised once")
        assert.are.equal(1, raises.deploy_order, "deploy_order was raised ONCE")
        assert.are.equal(1, starts, "start_deploy_phase ran ONCE")
        assert.is_true(rawequal(first_deploy_state, State.deploy_state), "deploy_state was not rebuilt")
        assert.are.equal("player1", State.deploy_state.active_deployer)
    end)

    it("setup -> refresh -> deploy: the same shape through the setup branch", function()
        State.current_phase = "setup"
        State.round = 1
        State.placement = { stage = "done", completed = true }

        local new_phase = Phases.advance()

        assert.are.equal("deploy", new_phase)
        assert.are.equal(1, State.round, "the setup branch does not start a new round")
        assert.are.same({ { "setup", "refresh" }, { "refresh", "deploy" } }, phase_changes)
        assert.are.equal(1, raises.deploy_order, "deploy_order was raised ONCE")
        assert.are.equal(1, starts, "start_deploy_phase ran ONCE")
        assert.is_true(rawequal(first_deploy_state, State.deploy_state), "deploy_state was not rebuilt")
    end)

    it("the refresh transition is announced BEFORE the refresh draw runs", function()
        State.current_phase = "end_phase"
        State.round = 1
        local hand_at_refresh_entry
        Events.on("on_phase_change", function(_, new)
            if new == "refresh" then
                hand_at_refresh_entry = #State.players.player1.hand
            end
        end, { source_id = "s49_refresh_probe" })

        Phases.advance()

        assert.are.equal(0, hand_at_refresh_entry, "the listener ran before the draw, with the phase just entered")
        assert.are.equal(Config.CARDS_DRAWN_PER_REFRESH, #State.players.player1.hand)
    end)

    it("a plain branch (deploy -> action) still announces itself exactly once with the right pair", function()
        State.current_phase = "deploy"

        local new_phase = Phases.advance()

        assert.are.equal("action", new_phase)
        assert.are.same({ { "deploy", "action" } }, phase_changes)
        assert.is_nil(raises.deploy_order)
        assert.are.equal(0, starts)
    end)
end)

describe("S49 review R1: the endgame gate in Phases.advance reads the phase it ENTERED, not the live field", function()
    before_each(function()
        reset_all()
        _G.printToAll = function() end
    end)

    it(
        "a listener that runs the round inline to end_phase does not make the outer advance re-run process_end_phase",
        function()
            -- The sibling of CA-4 one line lower: the outer frame used to gate the
            -- endgame step on a re-read of State.current_phase. A nested chain
            -- (here: the action-entry listener advances straight to end_phase,
            -- the way a bot answering in the same frame would) leaves the field at
            -- "end_phase" for the OUTER deploy->action frame too, which then ran
            -- process_end_phase a second time: a duplicate claim prompt, or a
            -- duplicate win check.
            State.current_phase = "deploy"
            local calls = 0
            Endgame.process_end_phase = function()
                calls = calls + 1 -- an outstanding async prompt: the callback never fires
            end
            Events.on("on_phase_change", function(_, new)
                if new == "action" then
                    Phases.advance()
                end
            end, { source_id = "s49_inline_round" })

            Phases.advance()

            assert.are.equal("end_phase", State.current_phase)
            assert.are.equal(1, calls, "process_end_phase ran once, from the frame that entered end_phase")
        end
    )
end)

describe("S49 review R3: TestRunner._execute gives back what a scenario's State.init() wipes", function()
    before_each(function()
        reset_all()
        _G.printToAll = function() end
    end)

    it("the bot roster and hot_seat survive a scenario that calls State.init()", function()
        -- Neither field rides on the state snapshot: bot_players is not
        -- serialised, and the restore keeps whichever hot_seat is LIVE at
        -- restore time (the post-init true). A bot session that ran
        -- `run_test all` used to come out with an empty roster and hot seat
        -- forced on.
        State.bot_players.player2 = true
        State.hot_seat = false

        local r = TestRunner._execute("s49_roster", function()
            State.init()
        end)

        assert.is_true(r.passed)
        assert.is_true(State.is_bot("player2"), "the roster came back")
        assert.is_false(State.hot_seat, "hot_seat came back")
    end)
end)

describe("S49 CA-5: the bot roster survives the in-VM new-game reset", function()
    before_each(function()
        reset_all()
        _G.printToAll = function() end
    end)

    it("Setup.reset_for_new_game keeps State.bot_players", function()
        State.bot_players.player2 = true

        Setup.reset_for_new_game()

        assert.is_true(State.is_bot("player2"), "the bot seat is still a bot after the reset")
        assert.is_false(State.is_bot("player1"))
    end)

    it("a reset with no roster leaves it empty", function()
        Setup.reset_for_new_game()

        assert.are.same({}, State.bot_players)
    end)
end)

describe("S49 game-over seat badge", function()
    local ui_calls

    local function last_write(id, attr)
        local val
        for _, c in ipairs(ui_calls) do
            if c.id == id and c.attr == attr then
                val = c.val
            end
        end
        return val
    end

    before_each(function()
        reset_all()
        ui_calls = {}
        _G.UI.setAttribute = function(id, attr, val)
            table.insert(ui_calls, { id = id, attr = attr, val = val })
        end
    end)

    it("reads P<winner> Wins in the winner's colour once a result is set", function()
        State.active_player = "player1"
        State.current_phase = "game_over"
        State.game_result = { winner = "player2", reason = "mastery" }

        UI_Engine.update()

        assert.are.equal("P2 Wins", last_write("engineActivePlayer", "text"))
        assert.are.equal("#6BA3FF", last_write("engineActivePlayer", "color"))
        assert.are.equal("Phase: GAME OVER", last_write("enginePhase", "text"))
    end)

    it("a player1 win paints the red badge whoever was active", function()
        State.active_player = "player2"
        State.game_result = { winner = "player1", reason = "empty_deck" }

        UI_Engine.update()

        assert.are.equal("P1 Wins", last_write("engineActivePlayer", "text"))
        assert.are.equal("#FF6B6B", last_write("engineActivePlayer", "color"))
    end)

    it("without a result the badge is the active seat's turn, as before", function()
        State.active_player = "player1"
        State.current_phase = "action"

        UI_Engine.update()

        assert.are.equal("P1 Turn", last_write("engineActivePlayer", "text"))
        assert.are.equal("#FF6B6B", last_write("engineActivePlayer", "color"))
    end)
end)

-- S99 F5 (seen live, hot seat): the strip read "P1 Turn" while the prompt was
-- Blue's d20 roll. A roll prompt names its own seat (context.roll_for); the
-- strip follows it for as long as that prompt is up, and no state is written.
describe("S99 the turn strip during a roll-off prompt", function()
    local ui_calls

    local function last_write(id, attr)
        local val
        for _, c in ipairs(ui_calls) do
            if c.id == id and c.attr == attr then
                val = c.val
            end
        end
        return val
    end

    before_each(function()
        reset_all()
        ui_calls = {}
        _G.UI.setAttribute = function(id, attr, val)
            table.insert(ui_calls, { id = id, attr = attr, val = val })
        end
        State.active_player = "player1"
        State.current_phase = "setup"
    end)

    it("names the seat that has to roll, in its colour", function()
        State.pending_decision =
            { type = "setup_bid_tiebreak_roll", context = { label = "TERRAIN ORDER", roll_for = "player2" } }

        UI_Engine.update()

        assert.are.equal("P2 Turn", last_write("engineActivePlayer", "text"))
        assert.are.equal("#6BA3FF", last_write("engineActivePlayer", "color"))
        assert.are.equal("player1", State.active_player)
    end)

    it("falls back to the decision's own seat, then to the active seat", function()
        State.active_player = "player2"
        State.pending_decision = { type = "setup_bid_tiebreak_roll", player_key = "player1", context = {} }
        UI_Engine.update()
        assert.are.equal("P1 Turn", last_write("engineActivePlayer", "text"))

        State.pending_decision = { type = "setup_bid_tiebreak_roll" }
        UI_Engine.update()
        assert.are.equal("P2 Turn", last_write("engineActivePlayer", "text"))
    end)

    -- S193 (2.3) amended: turn-owner prompts (a mulligan among them) now move
    -- the strip to their seat; a REACTION prompt is the "other prompt" that
    -- must still leave it on the active seat.
    it("a reaction prompt leaves the strip on the active seat", function()
        State.pending_decision = { type = "swift_reaction", player_key = "player2", context = { roll_for = "player2" } }

        UI_Engine.update()

        assert.are.equal("P1 Turn", last_write("engineActivePlayer", "text"))
    end)

    it("raising the roll prompt repaints the strip", function()
        local d = { type = "setup_bid_tiebreak_roll", context = { label = "TERRAIN ORDER", roll_for = "player2" } }
        State.pending_decision = d
        local real = Combat.await_player_roll
        Combat.await_player_roll = function() end

        UI_Decision._show_setup_bid_tiebreak_roll(d)

        Combat.await_player_roll = real
        assert.are.equal("P2 Turn", last_write("engineActivePlayer", "text"))
    end)
end)
