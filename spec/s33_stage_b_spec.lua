-- S33 Stage B — the four `Actions.perform_attack` timing windows.
--
-- `attack_declared`, `after_attack_roll`, `hit_scored` and `action_resolved`
-- were all BARE two-argument `SpellsSwift.check_timing_window` calls, which the
-- §52 guard short-circuits for any caller that passes no continuation. They
-- resolved in specs (which install `State._decision_auto_resolver`) and nowhere
-- else, so the five cards behind them had never been playable at a table.
--
-- What these specs pin, per window:
--   * the DUAL ARM — a caller with a callback gets a three-argument call; a
--     caller without one keeps the EXACT two-argument call, which
--     `select("#", ...)` can tell apart from a third argument that is nil;
--   * genuine SUSPENSION — the attack does not proceed while the responder is
--     still being asked;
--   * the in-place context mutation still lands — five of the eight windows
--     answer by writing into the trigger context (`new_target_id`,
--     `new_die_value`, `acc_modifier`, `converted_to_graze`), and every one of
--     those reads had to move INTO the continuation;
--   * both ELSE paths still reach the tail — `hit_scored` sits inside a
--     hit/crit test and `action_resolved` inside a not-resolving-a-swift test,
--     so a miss and a nested swift must still finish the attack.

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

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S33 Stage B — perform_attack windows", function()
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
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
        Combat._die_override = nil
    end)

    local function make_unit(opts)
        opts = opts or {}
        local uid = State.add_test_unit(opts)
        EffectRegistry.register_unit_skills(uid)
        return uid
    end

    local function activate_unit(unit_id)
        local unit = State.units[unit_id]
        State.activation_order = {
            last_player = (unit.owner == "player1") and "player2" or "player1",
            player1_done = false,
            player2_done = false,
        }
        Actions.begin_activation(unit_id)
    end

    local function give_spell(player_key, card_name, echo)
        table.insert(State.players[player_key].hand, card_name)
        State.players[player_key].echo = echo or 20
    end

    ---Record every call made to SpellsSwift.check_timing_window, including the
    ---ARGUMENT COUNT, and still run the real function. `select("#", ...)` is the
    ---only way to tell "called with two arguments" apart from "called with a
    ---third argument that happens to be nil" — and that distinction IS the
    ---no-regression contract for bare callers.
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

    ---Capture the swift_reaction prompt instead of answering it, so a test can
    ---prove the attack really is parked on the responder rather than merely
    ---calling back with a callback.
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
    -- attack_declared — Shifting Winds, Rush of Salvation
    -- =========================================================
    describe("attack_declared", function()
        it("passes a continuation when the caller supplied a callback", function()
            local calls, restore = spy_window()
            local uid = make_unit({ unit_id = "a", owner = "player1", position = { 0, 1, 0 } })
            make_unit({ unit_id = "d", owner = "player2", position = { 1, 1, 0 } })
            activate_unit(uid)
            Combat._die_override = 15
            Actions.perform_attack("a", "d", "melee", function() end)
            restore()

            local declared = calls_for(calls, "attack_declared")
            assert.are.equal(1, #declared)
            assert.are.equal(3, declared[1].argc)
            assert.is_function(declared[1].on_done)
        end)

        it("keeps the EXACT two-argument call when the caller supplied none", function()
            local calls, restore = spy_window()
            local uid = make_unit({ unit_id = "a", owner = "player1", position = { 0, 1, 0 } })
            make_unit({ unit_id = "d", owner = "player2", position = { 1, 1, 0 } })
            activate_unit(uid)
            Combat._die_override = 15
            Actions.perform_attack("a", "d", "melee")
            restore()

            local declared = calls_for(calls, "attack_declared")
            assert.are.equal(1, #declared)
            assert.are.equal(2, declared[1].argc, "a bare caller must not gain a third argument, even a nil one")
        end)

        -- S65 (CA-14): the redirect stands OFF the attacker's line to the
        -- original target -- units screen LoS now, and the filter refuses a
        -- redirect the attacker cannot see.
        it("suspends the attack until the responder answers", function()
            local uid = make_unit({ unit_id = "a", owner = "player1", position = { 0, 1, 0 } })
            make_unit({ unit_id = "d", owner = "player2", position = { 3, 1, 0 } })
            local redirect = make_unit({ unit_id = "r", owner = "player2", position = { 5, 1, 3 } })
            State.units.a.stats.rng = 12
            activate_unit(uid)
            give_spell("player2", "Shifting Winds")
            local prompts = capture_prompts()
            Combat._die_override = 15

            local done = false
            Actions.perform_attack("a", "d", "ranged", function()
                done = true
            end)

            assert.are.equal(1, #prompts, "the window never reached the responder")
            assert.is_false(done, "the attack resolved underneath an open reaction window")

            State.resolve_decision({ card_name = "Shifting Winds", targets = { redirect } })
            assert.is_true(done, "answering the window did not resume the attack")
        end)

        it("still redirects the attack when the answer arrives asynchronously", function()
            -- The window answers by MUTATING the context (`new_target_id`), and
            -- the read of that field had to move into the continuation. It also
            -- reassigns the `target_id` upvalue every closure below reads.
            local uid = make_unit({ unit_id = "a", owner = "player1", position = { 0, 1, 0 } })
            make_unit({ unit_id = "d", owner = "player2", position = { 3, 1, 0 }, health = 10, max_health = 10 })
            local redirect =
                make_unit({ unit_id = "r", owner = "player2", position = { 5, 1, 3 }, health = 10, max_health = 10 })
            State.units.a.stats.rng = 12
            activate_unit(uid)
            give_spell("player2", "Shifting Winds")
            capture_prompts()
            Combat._die_override = 20

            local result_data
            Actions.perform_attack("a", "d", "ranged", function(r)
                result_data = r
            end)
            State.resolve_decision({ card_name = "Shifting Winds", targets = { redirect } })

            assert.is_table(result_data)
            assert.is_true(result_data.valid)
            assert.are.equal(10, State.units.d.health, "the original target was hit anyway")
            assert.is_true(State.units.r.health < 10, "the redirect target was not hit")
        end)
    end)

    -- =========================================================
    -- after_attack_roll — Brewing Fate, Fortune's Favor
    -- =========================================================
    describe("after_attack_roll", function()
        local function setup_melee()
            local uid = make_unit({ unit_id = "a", owner = "player1", position = { 0, 1, 0 } })
            make_unit({
                unit_id = "d",
                owner = "player2",
                position = { 1, 1, 0 },
                health = 20,
                max_health = 20,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 12, hp = 20 },
            })
            activate_unit(uid)
            return uid
        end

        it("passes a continuation when the caller supplied a callback", function()
            local calls, restore = spy_window()
            setup_melee()
            Combat._die_override = 5
            Actions.perform_attack("a", "d", "melee", function() end)
            restore()

            local rolled = calls_for(calls, "after_attack_roll")
            assert.are.equal(1, #rolled)
            assert.are.equal(3, rolled[1].argc)
            assert.is_function(rolled[1].on_done)
        end)

        it("keeps the EXACT two-argument call when the caller supplied none", function()
            local calls, restore = spy_window()
            setup_melee()
            Combat._die_override = 5
            Actions.perform_attack("a", "d", "melee")
            restore()

            local rolled = calls_for(calls, "after_attack_roll")
            assert.are.equal(1, #rolled)
            assert.are.equal(2, rolled[1].argc)
        end)

        it("still substitutes the die value when the answer arrives asynchronously", function()
            -- S34 Stage G: the card's roll-then-offer picker landed, so the
            -- unsuppress hook that used to bracket this test is gone (its own
            -- comment said to delete it when the card lands) and the offer
            -- below comes through the genuine availability scan. What is
            -- under test is still the WINDOW's `new_die_value` read moving
            -- into the continuation, not the picker -- the scripted slice
            -- short-circuits the walk at door 9, in the resolver's NEW
            -- positional shape (targets[1] = the rolled extra die,
            -- targets[2] = the choice).
            setup_melee()
            give_spell("player2", "Fortune's Favor")
            capture_prompts()
            Combat._die_override = 1

            local result_data
            Actions.perform_attack("a", "d", "melee", function(r)
                result_data = r
            end)
            State.resolve_decision({ card_name = "Fortune's Favor", targets = { 20, "new" } })

            assert.is_table(result_data)
            assert.are.equal(20, result_data.die_value, "the substituted die never reached resolve_attack")
        end)

        it("still applies the ACC modifier when the answer arrives asynchronously", function()
            -- The acc_modifier arm registers a one-shot on_compute_stat handler
            -- and deregisters it after the roll resolves. Both halves are now on
            -- the far side of a player decision.
            setup_melee()
            give_spell("player2", "Brewing Fate")
            capture_prompts()
            Combat._die_override = 10

            local result_data
            Actions.perform_attack("a", "d", "melee", function(r)
                result_data = r
            end)
            State.resolve_decision({ card_name = "Brewing Fate", targets = { "minus" } })

            assert.is_table(result_data)
            assert.are.equal(-3, result_data.acc, "the temporary ACC modifier never applied")
            -- and it must not survive the attack that installed it
            assert.are.equal(0, Combat.effective_stat("a", "acc", {}))
        end)
    end)

    -- =========================================================
    -- hit_scored — Disembody
    -- =========================================================
    describe("hit_scored", function()
        local function setup_hit()
            local uid = make_unit({ unit_id = "a", owner = "player1", position = { 0, 1, 0 } })
            make_unit({ unit_id = "d", owner = "player2", position = { 1, 1, 0 }, health = 20, max_health = 20 })
            activate_unit(uid)
            return uid
        end

        it("passes a continuation on a hit when the caller supplied a callback", function()
            local calls, restore = spy_window()
            setup_hit()
            Combat._die_override = 20
            Actions.perform_attack("a", "d", "melee", function() end)
            restore()

            local hit = calls_for(calls, "hit_scored")
            assert.are.equal(1, #hit)
            assert.are.equal(3, hit[1].argc)
        end)

        it("keeps the EXACT two-argument call on a hit when the caller supplied none", function()
            local calls, restore = spy_window()
            setup_hit()
            Combat._die_override = 20
            Actions.perform_attack("a", "d", "melee")
            restore()

            local hit = calls_for(calls, "hit_scored")
            assert.are.equal(1, #hit)
            assert.are.equal(2, hit[1].argc)
        end)

        it("still reaches the tail when the attack MISSED and the window never opened", function()
            -- The `else` path. `hit_scored` sits inside `if rt == "hit" or
            -- "crit_hit"`; a miss must still finish the attack.
            local calls, restore = spy_window()
            setup_hit()
            State.units.d.stats.def = 30
            Combat._die_override = 1

            local result_data
            Actions.perform_attack("a", "d", "melee", function(r)
                result_data = r
            end)
            restore()

            assert.are.equal(0, #calls_for(calls, "hit_scored"))
            assert.is_table(result_data, "a miss never reached the attack callback")
            assert.is_true(result_data.valid)
        end)

        it("still converts the hit to a graze when the answer arrives asynchronously", function()
            setup_hit()
            give_spell("player2", "Disembody")
            capture_prompts()
            Combat._die_override = 20

            local result_data
            Actions.perform_attack("a", "d", "melee", function(r)
                result_data = r
            end)
            State.resolve_decision({ card_name = "Disembody" })

            assert.is_table(result_data)
            assert.are.equal("graze", result_data.result_type, "the hit was never converted")
            assert.is_true(result_data.converted_to_graze)
        end)
    end)

    -- =========================================================
    -- action_resolved — Arcane Mirroring
    -- =========================================================
    describe("action_resolved", function()
        local function setup_resolved()
            local uid = make_unit({ unit_id = "a", owner = "player1", position = { 0, 1, 0 } })
            make_unit({ unit_id = "d", owner = "player2", position = { 1, 1, 0 }, health = 20, max_health = 20 })
            activate_unit(uid)
            return uid
        end

        it("passes a continuation when the caller supplied a callback", function()
            local calls, restore = spy_window()
            setup_resolved()
            Combat._die_override = 20
            Actions.perform_attack("a", "d", "melee", function() end)
            restore()

            local resolved = calls_for(calls, "action_resolved")
            assert.are.equal(1, #resolved)
            assert.are.equal(3, resolved[1].argc)
        end)

        it("keeps the EXACT two-argument call when the caller supplied none", function()
            local calls, restore = spy_window()
            setup_resolved()
            Combat._die_override = 20
            Actions.perform_attack("a", "d", "melee")
            restore()

            local resolved = calls_for(calls, "action_resolved")
            assert.are.equal(1, #resolved)
            assert.are.equal(2, resolved[1].argc)
        end)

        it("still reaches the tail when a swift is resolving and the window is skipped", function()
            -- The other `else` path: `action_resolved` sits inside
            -- `if not ResolutionStack.is_resolving("swift")`.
            local calls, restore = spy_window()
            setup_resolved()
            Combat._die_override = 20
            ResolutionStack.push({ type = "swift", source_id = "probe", context = {} })

            local result_data
            Actions.perform_attack("a", "d", "melee", function(r)
                result_data = r
            end)
            ResolutionStack.pop()
            restore()

            assert.are.equal(0, #calls_for(calls, "action_resolved"))
            assert.is_table(result_data, "the attack never reached its callback with a swift on the stack")
            assert.is_true(result_data.valid)
        end)

        it("suspends the attack callback until the responder answers", function()
            setup_resolved()
            give_spell("player2", "Arcane Mirroring")
            -- Give the responder an ally that can legally mirror the attack.
            make_unit({ unit_id = "ally", owner = "player2", position = { 1, 1, 1 } })
            local prompts = capture_prompts()
            Combat._die_override = 20

            local done = false
            Actions.perform_attack("a", "d", "melee", function()
                done = true
            end)

            assert.is_true(#prompts >= 1, "the action_resolved window never reached the responder")
            assert.is_false(done, "the attack callback ran underneath an open reaction window")

            State.resolve_decision(nil)
            assert.is_true(done, "passing the window did not resume the attack")
        end)
    end)
end)
