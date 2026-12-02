-- S33 Stage C — the three `Actions.begin_activation` timing windows.
--
-- `first_activator_declared`, `enemy_activation_start` and `action_phase_any`
-- were bare two-argument emitters, so the four cards behind them (Seize the
-- Initiative, Curse of Lethargy, Dreadheart's Presence, Endless Rage) had never
-- prompted at a table.
--
-- ⚠️ THIS ONE IS NOT A COPY OF THE OTHERS. `Actions.begin_activation` RETURNS
-- SYNCHRONOUSLY, and its caller reads that return inline — a seize comes back as
-- `{valid=false, seized=true, new_initiative=...}`. Converting it is a contract
-- change, not an added argument, so the function is dual-armed on
-- `on_done ~= nil`: the six `test_harness.lua` callers and every spec that reads
-- the return keep the synchronous shape, and only a caller that supplies a
-- continuation can suspend.
--
-- The two activation-start windows are SEQUENTIAL in one `if`: window 1's
-- continuation opens window 2, and window 2's continuation runs the tail.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("bridge")
require("movement")
require("engagement")
require("hud_compat")
require("combat")
require("phases")
require("effects.templates")
require("actions")
require("effects.spells")
require("effects.resolution")
require("effects.spells_swift")
require("bidding") -- S51 CA-36: Seize routes through Bidding.set_initiative

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S33 Stage C — begin_activation windows", function()
    before_each(function()
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        SpellsSwift.reset()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
        State.initiative = "player1"
        State.activation_order = {
            last_player = nil,
            player1_done = false,
            player2_done = false,
        }
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
    end)

    local function make_unit(opts)
        opts = opts or {}
        local uid = State.add_test_unit(opts)
        EffectRegistry.register_unit_skills(uid)
        return uid
    end

    local function give_spell(player_key, card_name, echo)
        table.insert(State.players[player_key].hand, card_name)
        State.players[player_key].echo = echo or 20
    end

    local function spy_window()
        local calls = {}
        local original = SpellsSwift.check_timing_window
        SpellsSwift.check_timing_window = function(...)
            local argc = select("#", ...)
            local window_type, context, on_done = ...
            table.insert(calls, { argc = argc, window = window_type, context = context, on_done = on_done })
            return original(window_type, context, on_done)
        end
        return calls, function()
            SpellsSwift.check_timing_window = original
        end
    end

    local function calls_for(calls, window)
        local out = {}
        for _, c in ipairs(calls) do
            if c.window == window then
                table.insert(out, c)
            end
        end
        return out
    end

    local function capture_prompts()
        local seen = {}
        State._on_pending_decision = function(d)
            if d.type == "swift_reaction" then
                table.insert(seen, d)
            end
        end
        return seen
    end

    -- =========================================================
    -- The synchronous contract is unchanged for a bare caller
    -- =========================================================
    describe("the synchronous arm", function()
        it("still returns {valid=true} inline when no continuation is supplied", function()
            make_unit({ unit_id = "u1", owner = "player1" })
            local result = Actions.begin_activation("u1")
            assert.is_table(result)
            assert.is_true(result.valid)
            assert.is_true(State.units.u1.exhausted)
            assert.is_table(State.current_activation)
            assert.are.equal("u1", State.current_activation.unit_id)
        end)

        it("still returns the refusal inline for a unit that cannot activate", function()
            make_unit({ unit_id = "u1", owner = "player1", exhausted = true })
            local result = Actions.begin_activation("u1")
            assert.is_table(result)
            assert.is_false(result.valid)
            assert.are.equal("unit is exhausted", result.reason)
        end)

        it("keeps the EXACT two-argument call on all three windows", function()
            local calls, restore = spy_window()
            make_unit({ unit_id = "u1", owner = "player1" })
            Actions.begin_activation("u1")
            restore()

            for _, w in ipairs({ "first_activator_declared", "enemy_activation_start", "action_phase_any" }) do
                local got = calls_for(calls, w)
                assert.are.equal(1, #got, w .. " did not fire exactly once")
                assert.are.equal(2, got[1].argc, w .. " gained a third argument on the bare path")
            end
        end)
    end)

    -- =========================================================
    -- The asynchronous arm
    -- =========================================================
    describe("the asynchronous arm", function()
        it("delivers {valid=true} through the continuation", function()
            make_unit({ unit_id = "u1", owner = "player1" })
            local got = nil
            Actions.begin_activation("u1", function(r)
                got = r
            end)
            assert.is_table(got)
            assert.is_true(got.valid)
        end)

        it("delivers a refusal through the continuation too", function()
            make_unit({ unit_id = "u1", owner = "player1", exhausted = true })
            local got = nil
            Actions.begin_activation("u1", function(r)
                got = r
            end)
            assert.is_table(got)
            assert.is_false(got.valid)
        end)

        it("passes a continuation to all three windows", function()
            local calls, restore = spy_window()
            make_unit({ unit_id = "u1", owner = "player1" })
            Actions.begin_activation("u1", function() end)
            restore()

            for _, w in ipairs({ "first_activator_declared", "enemy_activation_start", "action_phase_any" }) do
                local got = calls_for(calls, w)
                assert.are.equal(1, #got, w .. " did not fire exactly once")
                assert.are.equal(3, got[1].argc, w .. " stayed bare on the CPS path")
                assert.is_function(got[1].on_done)
            end
        end)

        it("delivers exactly once", function()
            make_unit({ unit_id = "u1", owner = "player1" })
            local count = 0
            Actions.begin_activation("u1", function()
                count = count + 1
            end)
            assert.are.equal(1, count)
        end)
    end)

    -- =========================================================
    -- first_activator_declared — Seize the Initiative
    -- =========================================================
    describe("first_activator_declared", function()
        it("suspends before ANY state mutation and hands back the seize", function()
            make_unit({ unit_id = "u1", owner = "player1" })
            give_spell("player2", "Seize the Initiative")
            local prompts = capture_prompts()

            local got = "not delivered"
            Actions.begin_activation("u1", function(r)
                got = r
            end)

            assert.are.equal(1, #prompts, "the window never reached the responder")
            assert.are.equal("not delivered", got, "begin_activation answered before the responder did")
            -- Nothing may have moved yet: this window fires before the exhaust.
            assert.is_false(State.units.u1.exhausted)
            assert.is_nil(State.current_activation)

            State.resolve_decision({ card_name = "Seize the Initiative" })

            assert.is_table(got)
            assert.is_false(got.valid)
            assert.is_true(got.seized)
            assert.are.equal("player2", got.new_initiative)
            assert.are.equal("player2", State.initiative)
            -- Still nothing mutated for the seat that lost the declaration.
            assert.is_false(State.units.u1.exhausted)
            assert.is_nil(State.current_activation)
        end)

        it("proceeds to activate when the responder passes", function()
            make_unit({ unit_id = "u1", owner = "player1" })
            give_spell("player2", "Seize the Initiative")
            capture_prompts()

            local got = nil
            Actions.begin_activation("u1", function(r)
                got = r
            end)
            State.resolve_decision(nil)

            assert.is_table(got)
            assert.is_true(got.valid)
            assert.is_true(State.units.u1.exhausted)
        end)

        it("does not fire once the round's first activation has happened", function()
            local calls, restore = spy_window()
            State.activation_order.last_player = "player2"
            make_unit({ unit_id = "u1", owner = "player1" })
            Actions.begin_activation("u1", function() end)
            restore()
            assert.are.equal(0, #calls_for(calls, "first_activator_declared"))
        end)
    end)

    -- =========================================================
    -- enemy_activation_start / action_phase_any — sequential
    -- =========================================================
    describe("the two activation-start windows", function()
        it("opens action_phase_any only AFTER enemy_activation_start is answered", function()
            -- S79 F1 (R28-h): Endless Rage left `action_phase_any` (it is a
            -- proactive swift now), so no card prompts there any more. The
            -- SEQUENCING is still pinned -- by spying the window calls.
            make_unit({ unit_id = "u1", owner = "player1" })
            give_spell("player2", "Curse of Lethargy")
            State.players.player2.echo = 30

            local order = {}
            local real = SpellsSwift.check_timing_window
            SpellsSwift.check_timing_window = function(w, ctx, done)
                if w == "enemy_activation_start" or w == "action_phase_any" then
                    table.insert(order, w)
                end
                return real(w, ctx, done)
            end
            State._on_pending_decision = function() end

            Actions.begin_activation("u1", function() end)

            assert.are.same({ "enemy_activation_start" }, order, "both windows opened at once")
            assert.are.equal("swift_reaction", State.pending_decision and State.pending_decision.type)

            State.resolve_decision(nil)
            SpellsSwift.check_timing_window = real

            assert.are.equal(
                "action_phase_any",
                order[2],
                "action_phase_any never opened after the first window closed"
            )
        end)

        it("still reaches the tail when both windows are passed", function()
            make_unit({ unit_id = "u1", owner = "player1" })
            give_spell("player2", "Curse of Lethargy")
            capture_prompts()

            local got = nil
            Actions.begin_activation("u1", function(r)
                got = r
            end)
            State.resolve_decision(nil)

            assert.is_table(got)
            assert.is_true(got.valid)
        end)

        it("lets Curse of Lethargy take an AP off the activation it interrupted", function()
            make_unit({ unit_id = "u1", owner = "player1" })
            give_spell("player2", "Curse of Lethargy")
            capture_prompts()

            Actions.begin_activation("u1", function() end)
            State.resolve_decision({ card_name = "Curse of Lethargy" })

            assert.is_table(State.current_activation)
            assert.are.equal(Config.AP_PER_ACTIVATION - 1, State.current_activation.ap)
        end)
    end)

    -- =========================================================
    -- Phases._action_activate is the one production caller
    -- =========================================================
    describe("Phases._action_activate", function()
        it("passes a continuation, so a reaction can suspend the activation", function()
            make_unit({ unit_id = "u1", owner = "player1" })
            give_spell("player2", "Curse of Lethargy")
            local seen = {}
            State._on_pending_decision = function(d)
                table.insert(seen, d.type)
            end

            Phases._action_activate("player1", "u1")

            assert.are.equal("swift_reaction", seen[1], "the activation never opened the reaction window")
        end)

        it("still prompts for an action once the windows are passed", function()
            make_unit({ unit_id = "u1", owner = "player1" })
            local seen = {}
            State._on_pending_decision = function(d)
                table.insert(seen, d.type)
            end

            Phases._action_activate("player1", "u1")

            assert.is_table(State.pending_decision)
            assert.are.equal("action_choose_action", State.pending_decision.type)
        end)

        it("re-asks whose turn it is when the initiative was seized", function()
            make_unit({ unit_id = "u1", owner = "player1" })
            make_unit({ unit_id = "e1", owner = "player2" })
            give_spell("player2", "Seize the Initiative")
            capture_prompts()

            Phases._action_activate("player1", "u1")
            State.resolve_decision({ card_name = "Seize the Initiative" })

            assert.are.equal("player2", State.initiative)
            assert.is_table(State.pending_decision)
            assert.are.equal("action_select_unit", State.pending_decision.type)
            assert.are.equal("player2", State.pending_decision.player_key)
        end)
    end)
end)
