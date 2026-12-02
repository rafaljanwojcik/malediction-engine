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

-- File scope, and BEFORE test_harness is required. test_harness.lua registers
-- its scenario families behind existence gates -- the s21ui/s24ui block is
-- `if Terrain and EffectRegistry and APSkills and UI_Decision then` -- and
-- `require` memoises, so whichever spec file requires test_harness FIRST decides
-- which families exist for the whole run. This file was that first requirer with
-- none of those globals loaded, which registered 5 built-ins and silently
-- skipped every gated family: TestRunner.run("s21ui....") anywhere in the suite
-- then matched nothing and "passed" by doing nothing at all. Load the modules
-- the gates ask for, in build order, so the registry the specs below drive is
-- the same one the live game gets.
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
-- File scope, like every require above it. This one was inside
-- describe("TestRunner") and it flaked on roughly one --shuffle seed in three:
-- busted runs a describe's body when it REACHES that block, so whenever the
-- sibling describe("s21ui_env hot-seat sandboxing") below was scheduled first,
-- _G.TestRunner did not exist yet. Same hazard as spec/main_spec.lua and
-- spec/state_spec.lua (S24); see G8 in docs/architecture/engine_contracts.md.
require("test_harness")

describe("TestRunner", function()
    local saved_tests

    before_each(function()
        -- Save and clear registered tests for isolation
        saved_tests = TestRunner._tests
        TestRunner._tests = {}

        -- Ensure State/Events don't leak between tests
        _G.State = nil
        _G.Events = nil
    end)

    after_each(function()
        TestRunner._tests = saved_tests
    end)

    -- =========================================================
    -- Registration and listing
    -- =========================================================

    describe("register", function()
        it("adds a test to _tests", function()
            local fn = function() end
            TestRunner.register("my.test", fn)
            assert.is_not_nil(TestRunner._tests["my.test"])
            assert.are.equal(fn, TestRunner._tests["my.test"].fn)
        end)

        it("stores tags and description from opts", function()
            TestRunner.register("my.tagged", function() end, {
                tags = { "combat", "melee" },
                description = "A test with tags",
            })
            local entry = TestRunner._tests["my.tagged"]
            assert.are.same({ "combat", "melee" }, entry.tags)
            assert.are.equal("A test with tags", entry.description)
        end)

        it("defaults tags to empty table and description to empty string", function()
            TestRunner.register("my.defaults", function() end)
            local entry = TestRunner._tests["my.defaults"]
            assert.are.same({}, entry.tags)
            assert.are.equal("", entry.description)
        end)

        it("overwrites duplicate names", function()
            local fn1 = function() end
            local fn2 = function() end
            TestRunner.register("dup", fn1)
            TestRunner.register("dup", fn2)
            assert.are.equal(fn2, TestRunner._tests["dup"].fn)
        end)
    end)

    describe("list", function()
        it("returns empty table when no tests registered", function()
            local result = TestRunner.list()
            assert.are.same({}, result)
        end)

        it("returns sorted array with name, tags, description", function()
            TestRunner.register("z.test", function() end, { tags = { "z" }, description = "Z" })
            TestRunner.register("a.test", function() end, { tags = { "a" }, description = "A" })
            local result = TestRunner.list()
            assert.are.equal(2, #result)
            assert.are.equal("a.test", result[1].name)
            assert.are.equal("z.test", result[2].name)
            assert.are.same({ "a" }, result[1].tags)
            assert.are.equal("A", result[1].description)
        end)
    end)

    -- =========================================================
    -- Assertion helpers
    -- =========================================================

    describe("assertion helpers", function()
        it("assert_eq passes when values match", function()
            TestRunner.register("t", function(ctx)
                ctx.assert_eq(42, 42, "should match")
            end)
            local result = TestRunner.run("t")
            assert.is_true(result.results[1].passed)
            assert.is_true(result.results[1].assertions[1].passed)
        end)

        it("assert_eq fails when values differ", function()
            TestRunner.register("t", function(ctx)
                ctx.assert_eq(1, 2, "mismatch")
            end)
            local result = TestRunner.run("t")
            assert.is_false(result.results[1].passed)
            local a = result.results[1].assertions[1]
            assert.is_false(a.passed)
            assert.are.equal("2", a.expected)
            assert.are.equal("1", a.actual)
        end)

        it("assert_true passes for true", function()
            TestRunner.register("t", function(ctx)
                ctx.assert_true(true, "is true")
            end)
            local result = TestRunner.run("t")
            assert.is_true(result.results[1].passed)
        end)

        it("assert_true fails for false, nil, 0, empty string", function()
            TestRunner.register("t", function(ctx)
                ctx.assert_true(false, "false")
                ctx.assert_true(nil, "nil")
                ctx.assert_true(0, "zero")
                ctx.assert_true("", "empty")
            end)
            local result = TestRunner.run("t")
            assert.is_false(result.results[1].passed)
            assert.are.equal(4, #result.results[1].assertions)
            for _, a in ipairs(result.results[1].assertions) do
                assert.is_false(a.passed)
            end
        end)

        it("assert_false passes for false", function()
            TestRunner.register("t", function(ctx)
                ctx.assert_false(false, "is false")
            end)
            local result = TestRunner.run("t")
            assert.is_true(result.results[1].passed)
        end)

        it("assert_false fails for true", function()
            TestRunner.register("t", function(ctx)
                ctx.assert_false(true, "not false")
            end)
            local result = TestRunner.run("t")
            assert.is_false(result.results[1].passed)
        end)

        it("assert_nil passes for nil", function()
            TestRunner.register("t", function(ctx)
                ctx.assert_nil(nil, "is nil")
            end)
            local result = TestRunner.run("t")
            assert.is_true(result.results[1].passed)
        end)

        it("assert_nil fails for non-nil", function()
            TestRunner.register("t", function(ctx)
                ctx.assert_nil(42, "not nil")
            end)
            local result = TestRunner.run("t")
            assert.is_false(result.results[1].passed)
        end)

        it("assert_gt passes when actual > threshold", function()
            TestRunner.register("t", function(ctx)
                ctx.assert_gt(10, 5, "10 > 5")
            end)
            local result = TestRunner.run("t")
            assert.is_true(result.results[1].passed)
        end)

        it("assert_gt fails when actual <= threshold", function()
            TestRunner.register("t", function(ctx)
                ctx.assert_gt(5, 5, "5 not > 5")
            end)
            local result = TestRunner.run("t")
            assert.is_false(result.results[1].passed)
        end)

        it("assert_contains passes when value in array", function()
            TestRunner.register("t", function(ctx)
                ctx.assert_contains({ 1, 2, 3 }, 2, "has 2")
            end)
            local result = TestRunner.run("t")
            assert.is_true(result.results[1].passed)
        end)

        it("assert_contains fails when value not in array", function()
            TestRunner.register("t", function(ctx)
                ctx.assert_contains({ 1, 2, 3 }, 9, "no 9")
            end)
            local result = TestRunner.run("t")
            assert.is_false(result.results[1].passed)
        end)
    end)

    -- =========================================================
    -- Run with filters
    -- =========================================================

    describe("run", function()
        before_each(function()
            TestRunner.register("a.pass", function(ctx)
                ctx.assert_true(true, "ok")
            end, { tags = { "alpha" } })
            TestRunner.register("b.fail", function(ctx)
                ctx.assert_eq(1, 2, "bad")
            end, { tags = { "beta" } })
            TestRunner.register("c.alpha_too", function(ctx)
                ctx.assert_true(true, "ok")
            end, { tags = { "alpha" } })
        end)

        it("run('all') runs all registered tests", function()
            local result = TestRunner.run("all")
            assert.are.equal(3, result.summary.total)
            assert.are.equal(2, result.summary.passed)
            assert.are.equal(1, result.summary.failed)
        end)

        it("run(nil) behaves same as run('all')", function()
            local result = TestRunner.run(nil)
            assert.are.equal(3, result.summary.total)
        end)

        it("run('') behaves same as run('all')", function()
            local result = TestRunner.run("")
            assert.are.equal(3, result.summary.total)
        end)

        it("run with exact name runs only that test", function()
            local result = TestRunner.run("a.pass")
            assert.are.equal(1, result.summary.total)
            assert.are.equal(1, result.summary.passed)
            assert.are.equal("a.pass", result.results[1].test)
        end)

        it("run with nonexistent name returns failed not-found", function()
            local result = TestRunner.run("nope")
            assert.are.equal(1, result.summary.total)
            assert.are.equal(1, result.summary.failed)
            assert.is_truthy(result.results[1].error:find("Test not found"))
        end)

        it("run with @tag filters by tag", function()
            local result = TestRunner.run("@alpha")
            assert.are.equal(2, result.summary.total)
            assert.are.equal(2, result.summary.passed)
        end)

        it("run with nonexistent @tag runs zero tests", function()
            local result = TestRunner.run("@nope")
            assert.are.equal(0, result.summary.total)
        end)
    end)

    -- =========================================================
    -- pcall wrapping in _execute
    -- =========================================================

    describe("_execute", function()
        it("catches errors thrown by test function", function()
            local result = TestRunner._execute("crash", function()
                error("boom")
            end)
            assert.is_false(result.passed)
            assert.is_truthy(result.error:find("boom"))
        end)

        it("preserves assertions recorded before crash", function()
            local result = TestRunner._execute("crash", function(ctx)
                ctx.assert_true(true, "before crash")
                error("bang")
            end)
            assert.is_false(result.passed)
            assert.are.equal(1, #result.assertions)
            assert.is_true(result.assertions[1].passed)
        end)

        it("returns passed=true for a passing test", function()
            local result = TestRunner._execute("ok", function(ctx)
                ctx.assert_eq(1, 1, "one")
            end)
            assert.is_true(result.passed)
            assert.is_nil(result.error)
        end)
    end)

    -- =========================================================
    -- _connectivity test
    -- =========================================================

    describe("_connectivity", function()
        it("is registered by default after requiring test_harness", function()
            -- Restore the original tests to check module-level registration
            TestRunner._tests = saved_tests
            assert.is_not_nil(TestRunner._tests["_connectivity"])
            -- Re-clear for isolation
            TestRunner._tests = {}
        end)

        it("passes when getAllObjects returns non-empty table", function()
            -- Register connectivity test
            TestRunner.register("_connectivity", function(ctx)
                ctx.assert_true(Global ~= nil, "Global object exists")
                ctx.assert_true(type(getAllObjects) == "function", "TTS API available")
                local objects = getAllObjects()
                ctx.assert_true(type(objects) == "table", "getAllObjects returns table")
                ctx.assert_gt(#objects, 0, "at least one object on table")
                ctx.assert_true(TestRunner ~= nil, "TestRunner loaded")
                ctx.assert_true(type(TestRunner.run) == "function", "TestRunner.run is callable")
            end, { tags = { "connectivity" } })

            -- Override getAllObjects to return non-empty
            local orig = _G.getAllObjects
            _G.getAllObjects = function()
                return { { guid = "test" } }
            end

            local result = TestRunner.run("_connectivity")
            assert.is_true(result.results[1].passed)
            assert.are.equal(6, #result.results[1].assertions)

            _G.getAllObjects = orig
        end)

        it("fails when getAllObjects returns empty table", function()
            TestRunner.register("_connectivity", function(ctx)
                ctx.assert_true(Global ~= nil, "Global object exists")
                ctx.assert_true(type(getAllObjects) == "function", "TTS API available")
                local objects = getAllObjects()
                ctx.assert_true(type(objects) == "table", "getAllObjects returns table")
                ctx.assert_gt(#objects, 0, "at least one object on table")
            end, { tags = { "connectivity" } })

            -- Default mock: getAllObjects returns {}
            local result = TestRunner.run("_connectivity")
            assert.is_false(result.results[1].passed)
        end)

        it("short-circuits on failure when running all", function()
            -- Register a failing _connectivity
            TestRunner.register("_connectivity", function(ctx)
                ctx.assert_true(false, "forced fail")
            end, { tags = { "connectivity" } })

            -- Register another test that should be skipped
            TestRunner.register("other.test", function(ctx)
                ctx.assert_true(true, "should not run")
            end)

            local result = TestRunner.run("all")
            assert.are.equal(1, result.summary.failed)
            assert.are.equal(1, result.summary.skipped)
            assert.are.equal(2, result.summary.total)
            -- Only connectivity result in results array
            assert.are.equal(1, #result.results)
            assert.are.equal("_connectivity", result.results[1].test)
        end)

        it("does not short-circuit when connectivity passes", function()
            TestRunner.register("_connectivity", function(ctx)
                ctx.assert_true(true, "all good")
            end, { tags = { "connectivity" } })
            TestRunner.register("other.test", function(ctx)
                ctx.assert_true(true, "runs fine")
            end)

            local result = TestRunner.run("all")
            assert.are.equal(2, result.summary.total)
            assert.are.equal(2, result.summary.passed)
            assert.are.equal(0, result.summary.failed)
        end)
    end)

    -- =========================================================
    -- Consistency checks (guarded)
    -- =========================================================

    describe("consistency checks", function()
        it("all four are registered after requiring test_harness", function()
            TestRunner._tests = saved_tests
            assert.is_not_nil(TestRunner._tests["consistency.no_ghost_units"])
            assert.is_not_nil(TestRunner._tests["consistency.echo_non_negative"])
            assert.is_not_nil(TestRunner._tests["consistency.phase_valid"])
            assert.is_not_nil(TestRunner._tests["consistency.event_bus_clean"])
            TestRunner._tests = {}
        end)

        it("pass gracefully when State is nil", function()
            -- Re-register the consistency tests in our clean slate
            TestRunner._tests = saved_tests

            -- State is nil (set in before_each)
            local result = TestRunner.run("@consistency")
            assert.are.equal(4, result.summary.total)
            assert.are.equal(4, result.summary.passed)
            assert.are.equal(0, result.summary.failed)

            TestRunner._tests = {}
        end)
    end)

    -- =========================================================
    -- State snapshot/restore
    -- =========================================================

    describe("state snapshot/restore", function()
        it("does not crash when State is nil", function()
            local result = TestRunner._execute("no_state", function(ctx)
                ctx.assert_true(true, "works without State")
            end)
            assert.is_true(result.passed)
        end)

        it("calls snapshot before and restore after execution", function()
            local snapshot_called = false
            local restore_called = false
            local snapshot_data = { mock = true }

            _G.State = {
                snapshot = function()
                    snapshot_called = true
                    return snapshot_data
                end,
                restore_snapshot = function(snap)
                    restore_called = true
                    assert.are.equal(snapshot_data, snap)
                end,
            }

            TestRunner._execute("with_state", function(ctx)
                ctx.assert_true(true, "ok")
            end)

            assert.is_true(snapshot_called)
            assert.is_true(restore_called)
        end)

        it("restores snapshot even when test crashes", function()
            local restore_called = false

            _G.State = {
                snapshot = function()
                    return { mock = true }
                end,
                restore_snapshot = function()
                    restore_called = true
                end,
            }

            TestRunner._execute("crash_with_state", function()
                error("kaboom")
            end)

            assert.is_true(restore_called)
        end)
    end)

    -- =========================================================
    -- Events snapshot/restore
    -- =========================================================

    describe("events snapshot/restore", function()
        it("does not crash when Events is nil", function()
            -- Events is set to nil in before_each
            local result = TestRunner._execute("no_events", function(ctx)
                ctx.assert_true(true, "works without Events")
            end)
            assert.is_true(result.passed)
        end)

        it("calls Events.snapshot before and Events.restore after execution", function()
            local snapshot_called = false
            local restore_called = false
            local snapshot_data = { mock = true }

            _G.Events = {
                snapshot = function()
                    snapshot_called = true
                    return snapshot_data
                end,
                restore = function(snap)
                    restore_called = true
                    assert.are.equal(snapshot_data, snap)
                end,
            }

            TestRunner._execute("with_events", function(ctx)
                ctx.assert_true(true, "ok")
            end)

            assert.is_true(snapshot_called)
            assert.is_true(restore_called)
        end)

        it("restores Events even when test crashes", function()
            local restore_called = false

            _G.Events = {
                snapshot = function()
                    return { mock = true }
                end,
                restore = function()
                    restore_called = true
                end,
            }

            TestRunner._execute("crash_with_events", function()
                error("kaboom")
            end)

            assert.is_true(restore_called)
        end)

        it("survives test that calls Events.reset internally", function()
            local restore_called = false
            local restored_to = nil
            local snapshot_marker = { id = "captured" }

            _G.Events = {
                snapshot = function()
                    return snapshot_marker
                end,
                restore = function(snap)
                    restore_called = true
                    restored_to = snap
                end,
                reset = function() end,
            }

            TestRunner._execute("test_resets_events", function(ctx)
                _G.Events.reset()
                ctx.assert_true(true, "ok")
            end)

            assert.is_true(restore_called)
            assert.are.equal(snapshot_marker, restored_to)
        end)
    end)

    -- =========================================================
    -- clear_decision_residue
    -- =========================================================

    describe("clear_decision_residue", function()
        local saved_legacies

        before_each(function()
            saved_legacies = _G.Legacies
        end)

        after_each(function()
            _G.Legacies = saved_legacies
        end)

        -- Phase C Task 6 (Last Wail) review, fix round 1, Finding 4:
        -- Legacies.reset() existed (it clears Legacies._last_wail_active and
        -- Legacies._chain_sources) but nothing in test_harness.lua ever
        -- called it -- only spec/integration_spec.lua's own local
        -- reset_all() did. A leaked Legacies._last_wail_active = true (a
        -- render failure with no on_refused, a CLR NRE mid-sub-activation,
        -- or a prior scenario erroring out after Yes) would silently
        -- disable Last Wail for every LATER scenario in the same
        -- `run_test all` pass, including a sibling scenario that never
        -- touched Last Wail's own code at all. Mirrors the
        -- _draining_decision_queue / _decision_drain_promoted /
        -- _drain_pass_id / Actions._saved_activation resets already here.
        it("resets Legacies module state (e.g. Last Wail's re-entrancy latch)", function()
            _G.State = {
                clear_pending_decision = function() end,
            }
            local reset_called = false
            _G.Legacies = {
                _last_wail_active = true,
                reset = function()
                    reset_called = true
                    _G.Legacies._last_wail_active = false
                end,
            }

            TestRunner.clear_decision_residue()

            assert.is_true(
                reset_called,
                "Legacies.reset() must run so a leaked module-level latch cannot survive teardown"
            )
            assert.is_false(_G.Legacies._last_wail_active)
        end)

        it("does not crash when Legacies is nil", function()
            _G.State = {
                clear_pending_decision = function() end,
            }
            _G.Legacies = nil
            assert.has_no.errors(function()
                TestRunner.clear_decision_residue()
            end)
        end)
    end)
end)

-- =========================================================
-- s21ui_env and hot seat
--
-- The s21ui/s24ui scenarios drive the REAL HUD globals with no player
-- argument -- onDecisionBtn1(), onSwiftReactionBtn2Click(nil) -- and assert on
-- the REAL seat. Both only work in hot-seat mode: ui.lua's
-- _prompt_owner_ok(nil) short-circuits to true while State.hot_seat ~= false
-- and otherwise compares `nil` against the owner's colour, and
-- Bridge.switch_seat_for_player early-returns when hot_seat is false. So the
-- wrapper must PIN hot seat for the duration.
--
-- And it must put the caller's value back. State.restore_snapshot deliberately
-- does NOT carry hot_seat (_deserialize_keeping_hot_seat: the flag describes
-- who is at the table, not the game position), so nothing else in the teardown
-- covers it -- without an explicit restore, `run_test all` at a two-human table
-- silently leaves the live session in hot-seat mode until the next onLoad.
--
-- This describe is a SIBLING of describe("TestRunner") above on purpose: that
-- block swaps TestRunner._tests for an empty table and nils _G.State in its
-- before_each. These specs need the real registered scenarios and the real
-- State module.
-- =========================================================

describe("s21ui_env hot-seat sandboxing", function()
    local SCENARIO = "s21ui.hazard_lethal_drop_move"

    before_each(function()
        -- A well-formed State for the wrapper's own snapshot/restore to work
        -- against: the describe above deliberately nils _G.State, and these
        -- specs need the real module. This used to be load-bearing for a
        -- second, worse reason -- s21ui_env's reset() calls sat outside its own
        -- pcall and Terrain.reset() walked State.terrain_pieces unguarded, so
        -- without an init the wrapper threw and none of its teardown ran, which
        -- would have made these specs measure nothing. Both halves of that are
        -- fixed (A2), and the spec below proves it structurally by making the
        -- reset throw on purpose.
        State.init()
        assert.is_not_nil(
            TestRunner._tests[SCENARIO],
            "precondition: the s21ui scenarios are registered (they are gated on Terrain/UI_Decision/APSkills "
                .. "existing when test_harness is required)"
        )
    end)

    -- The scenario BODY cannot pass in a spec run: it drives the real HUD
    -- globals (onUnitActivateClick and friends) which live in main.lua and are
    -- not loaded here, so it throws inside s21ui_env's pcall. That is exactly
    -- the path under test -- the wrapper's contract is that its teardown runs
    -- and THEN re-raises, so a scenario that blows up in TTS cannot leave the
    -- live session mis-configured. What is asserted below is the wrapper's
    -- bookkeeping, never the scenario's own outcome.

    it("puts the caller's online-play mode back after the scenario", function()
        State.set_hot_seat(false)
        TestRunner.run(SCENARIO)
        assert.is_false(
            State.hot_seat,
            "the harness left the live session in hot-seat mode -- prompts visible to everyone and seat "
                .. "auto-switching back on -- until the next onLoad. State.restore_snapshot cannot cover this: "
                .. "it deliberately keeps the CURRENT hot_seat"
        )
    end)

    -- A2. The two reset() calls that bracket the wrapper's pcall sat OUTSIDE
    -- it, on BOTH sides. A throw from either one skips everything after it:
    -- State.restore_snapshot, State.set_hot_seat(hot_seat0) and
    -- TestRunner.restore_seat. That defeats the stated contract at the restore
    -- site -- it is deliberately ordered BEFORE the rethrow so a throwing
    -- scenario cannot strand the live session in hot-seat mode -- because a
    -- throw from the teardown itself never reaches the rethrow at all.
    --
    -- Terrain.reset() was the concrete thrower (it walked State.terrain_pieces
    -- with no nil guard; see spec/terrain_spec.lua), but the invariant is
    -- structural and must not depend on that one nil staying fixable. So this
    -- spec makes the reset throw unconditionally and asserts the bookkeeping
    -- survived it.
    --
    -- The assertion is the RECORDED pin/restore pair, not a sampled
    -- State.hot_seat: with the setup-side reset unguarded the wrapper dies
    -- before State.set_hot_seat(true) ever runs, so a sampled `is_false` would
    -- pass for exactly the wrong reason -- the flag was never touched. {true,
    -- false} is only reachable when BOTH sides are guarded: unguarded setup
    -- gives {}, guarded setup with unguarded teardown gives {true}.
    it("restores hot seat and the seat even when a teardown reset() throws", function()
        local calls = {}
        local orig_set = State.set_hot_seat
        State.set_hot_seat = function(v)
            table.insert(calls, v)
            return orig_set(v)
        end
        local seat_restored = false
        local orig_restore_seat = TestRunner.restore_seat
        TestRunner.restore_seat = function(s)
            seat_restored = true
            return orig_restore_seat(s)
        end
        Terrain.reset = function()
            error("terrain reset exploded")
        end

        orig_set(false)
        local run_ok, result = pcall(TestRunner.run, SCENARIO)
        State.set_hot_seat = orig_set
        TestRunner.restore_seat = orig_restore_seat
        if not run_ok then
            error(result)
        end

        assert.are.same(
            { true, false },
            calls,
            "a throwing reset() skipped the wrapper's hot-seat bookkeeping: expected pin true on entry and "
                .. "restore false on exit"
        )
        assert.is_false(State.hot_seat, "the live session was left in hot-seat mode by a throwing teardown")
        assert.is_true(
            seat_restored,
            "TestRunner.restore_seat never ran, so the human's seat stays wherever the scenario moved it"
        )
        -- And the failure is still reported rather than swallowed: guarding the
        -- reset must not turn a broken scenario into a green one.
        --
        -- NOTE what this pair does NOT prove. THIS scenario's body always
        -- throws headless (see the comment above this it-block), so
        -- `passed == false` and a non-nil `error` are already guaranteed by the
        -- BODY -- both would still hold with every line of reset reporting
        -- deleted. The pair is a guard against the fix swallowing an
        -- otherwise-reported failure, nothing more. The specs in
        -- "reset-failure reporting" below are the ones that put the RESET's own
        -- failure at risk.
        assert.is_false(result.results[1].passed)
        assert.is_not_nil(result.results[1].error)
    end)

    it("pins hot seat true for the duration, then restores the previous value", function()
        -- Recorded, not sampled. The pin is only observable from inside the
        -- body, which runs behind a pcall this spec cannot reach into -- and
        -- State.init() happens to leave hot_seat true anyway, so a sampled
        -- assertion would pass with no pin present at all.
        local calls = {}
        local orig_set = State.set_hot_seat
        State.set_hot_seat = function(v)
            table.insert(calls, v)
            return orig_set(v)
        end
        orig_set(false)
        local ok, err = pcall(TestRunner.run, SCENARIO)
        State.set_hot_seat = orig_set
        if not ok then
            error(err)
        end
        assert.are.same({ true, false }, calls, "expected exactly: pin true on entry, restore false on exit")
    end)
end)

-- =========================================================
-- Reset-failure reporting (s21_env / s21ui_env)
--
-- There are exactly TWO sandbox wrappers that guard the terrain reset --
-- s21_env and s21ui_env -- with a setup/teardown pair in each, four guarded
-- call sites in all. Not three: the A2 review brief said "all three wrappers"
-- and was wrong. Both wrappers are covered here.
--
-- The wrappers pcall the fallible teardown statements so a throwing reset
-- cannot abort the restores after it. A guard is only half a fix, though: the
-- caught error still has to reach the operator. It used to be RE-RAISED under
-- the precedence `ok > pre_ok > post_ok`, which has two problems these specs
-- pin down.
--
--  1. The re-raise was untested. The one spec that looked like coverage lives
--     in the describe above and runs a scenario whose body always throws
--     headless, so `ok` was already false and the assertion was satisfied by
--     the BODY's error every time. Deleting all four re-raise branches left the
--     suite green.
--
--  2. Worse, that same precedence DISCARDED the reset failure whenever the body
--     also failed -- no error, no printToAll, no assertion, nothing. In-TTS
--     `run_test all` against a genuinely broken Terrain.reset would report only
--     the body error; the operator fixes the body, re-runs, and only THEN meets
--     the reset fault. A scenario that keeps failing hides it forever.
--
-- So the reset failures now ride alongside the body's error as ctx assertions,
-- and the body's error stays the one that is re-raised. Both channels end up in
-- the JSON that `run_test` prints, so `reported()` below reads both.
-- =========================================================

describe("s21_env / s21ui_env reset-failure reporting", function()
    -- A scenario whose body PASSES in a busted run: s21.* drives engine calls
    -- only, never the main.lua HUD globals. That is what makes it usable here --
    -- the reset guard's own failure is then the ONLY thing that can turn it red,
    -- so an assertion on `passed` is genuinely at risk.
    local BODY_PASSES = "s21.hazardous_lethal_defeats"
    -- A scenario whose body ALWAYS throws in a busted run: it drives
    -- onUnitActivateClick and friends, which live in main.lua and are not
    -- loaded here. This is the "body also failed" case from finding 2.
    local BODY_FAILS = "s21ui.hazard_lethal_drop_move"
    local BOOM = "PROBE_RESET_EXPLODED"

    before_each(function()
        -- The describe("TestRunner") block deliberately nils _G.State and swaps
        -- the registry; these specs need the real module and the real scenarios.
        State.init()
        assert.is_not_nil(TestRunner._tests[BODY_PASSES], "precondition: the s21 scenarios are registered")
        assert.is_not_nil(TestRunner._tests[BODY_FAILS], "precondition: the s21ui scenarios are registered")
    end)

    ---Every channel a wrapper can report a teardown failure through: the error
    ---it re-raises AND the labels of any failed ctx assertion. Both are carried
    ---in the result table that `runTests` JSON-encodes, so both reach the
    ---operator. Reading both keeps these specs about "is the failure visible at
    ---all", not about which channel today's implementation happens to pick.
    ---@param res table one entry of TestRunner.run(...).results
    ---@return string
    local function reported(res)
        local parts = { tostring(res.error) }
        for _, a in ipairs(res.assertions or {}) do
            if not a.passed then
                table.insert(parts, tostring(a.label))
            end
        end
        return table.concat(parts, "\n")
    end

    ---@param haystack string
    ---@param needle string
    ---@return boolean
    local function contains(haystack, needle)
        return string.find(haystack, needle, 1, true) ~= nil
    end

    it("fails the scenario when Terrain.reset throws and the body PASSED", function()
        -- The precondition IS the point of this spec: assert it, so that the
        -- day this scenario starts failing headless for its own reasons, this
        -- spec goes red rather than quietly degrading into the tautology the
        -- old coverage was.
        local clean = TestRunner.run(BODY_PASSES).results[1]
        assert.is_true(
            clean.passed,
            "precondition: "
                .. BODY_PASSES
                .. " must pass headless, or the assertion below is satisfied by "
                .. "the body's own failure and proves nothing -- got: "
                .. reported(clean)
        )

        Terrain.reset = function()
            error(BOOM)
        end
        local res = TestRunner.run(BODY_PASSES).results[1]

        assert.is_false(
            res.passed,
            "a throwing Terrain.reset was swallowed: the sandbox reported a green scenario while its setup and "
                .. "teardown resets both blew up"
        )
        assert.is_true(
            contains(reported(res), BOOM),
            "the reset's own error text never reached the result: " .. reported(res)
        )
    end)

    it("still reports the reset failure when the body failed too", function()
        Terrain.reset = function()
            error(BOOM)
        end
        local res = TestRunner.run(BODY_FAILS).results[1]

        assert.is_false(res.passed)
        assert.is_true(
            contains(reported(res), BOOM),
            "the reset failure was DISCARDED because the body failed as well -- the G1-adjacent silent swallow. "
                .. "In-TTS this means `run_test all` against a broken Terrain.reset reports only the body error, "
                .. "and any scenario that keeps failing hides the reset fault indefinitely. Got: "
                .. reported(res)
        )
        -- Ordering is preserved, and deliberately so: the body's error is the
        -- one re-raised, the reset failures ride alongside it. Do not let a
        -- teardown fault displace the primary report.
        assert.is_not_nil(res.error, "the body's own error must still be the raised one")
        assert.is_false(
            contains(tostring(res.error), BOOM),
            "a teardown reset failure displaced the body's error as the primary report: " .. tostring(res.error)
        )
    end)

    it("a throwing teardown reset does not cost the wrapper its State.restore_snapshot", function()
        -- Guard-shape regression. The obvious tidy-up -- one pcall around the
        -- WHOLE teardown instead of one per fallible statement -- reads better
        -- and is strictly worse: Terrain.reset is the known thrower and sits
        -- BEFORE State.restore_snapshot, so a single wrapping guard turns a
        -- reset fault into a sandbox that never puts the live session's units
        -- back. Measured as a differential so it does not depend on how many
        -- times TestRunner._execute restores on its own.
        local count = 0
        local orig_restore = State.restore_snapshot
        State.restore_snapshot = function(s)
            count = count + 1
            return orig_restore(s)
        end

        TestRunner.run(BODY_PASSES)
        local clean_count = count

        count = 0
        Terrain.reset = function()
            error(BOOM)
        end
        TestRunner.run(BODY_PASSES)
        local thrown_count = count
        State.restore_snapshot = orig_restore

        assert.is_true(clean_count > 0, "precondition: the clean path restores at least once")
        assert.are.equal(
            clean_count,
            thrown_count,
            "a throwing Terrain.reset skipped a State.restore_snapshot that the clean path performs -- the "
                .. "sandbox's units are left in the live session"
        )
    end)
end)

-- =========================================================
-- S25 Stage C: the D4 / D5 turn-order scenarios (contract G4, item 6).
--
-- SIBLING describe, for the same reason as the two blocks above: the
-- describe("TestRunner") block swaps TestRunner._tests for an empty table and
-- nils _G.State.
--
-- These four are the only s2*ui scenarios in the file that can actually be RUN
-- here rather than merely inspected. Every other one drives onUnitActivateClick
-- / onObjectDrop, which live in main.lua and are not loaded by any spec; these
-- drive onDecisionBtn1 / onDecisionBtn2, which ui.lua defines (required at file
-- scope above). So the assertion below is the real outcome of the scenario, not
-- "the name is in the registry".
--
-- main.lua's State._on_pending_decision hook is the one piece still missing, and
-- the scenarios ASSERT it is present rather than working without it: without a
-- renderer the button click would fall back to the static DECISION_BTN_CHOICES
-- literal (the player1-has-initiative case) and quietly answer for the wrong
-- seat. Install the rendering half of main.lua's hook here -- the seat-handoff
-- half is main.lua's own and is covered by spec/main_spec.lua.
-- =========================================================

describe("S25 Stage C turn-order scenarios", function()
    local SCENARIOS = {
        "s25ui.deploy_order_self",
        "s25ui.deploy_order_opponent",
        "s25ui.first_activator_self",
        "s25ui.first_activator_opponent",
    }

    local saved_hook

    before_each(function()
        State.init()
        saved_hook = State._on_pending_decision
        State._on_pending_decision = function(d)
            UI_Decision.show(d)
        end
    end)

    after_each(function()
        State._on_pending_decision = saved_hook
    end)

    it("all four are registered", function()
        for _, name in ipairs(SCENARIOS) do
            assert.is_not_nil(TestRunner._tests[name], name .. " is not registered")
        end
    end)

    ---Everything a failed scenario reported, on one string.
    ---@param res table
    ---@return string
    local function detail(res)
        local parts = { tostring(res.error) }
        for _, a in ipairs(res.assertions or {}) do
            if not a.passed then
                table.insert(
                    parts,
                    tostring(a.label) .. " (expected " .. tostring(a.expected) .. ", got " .. tostring(a.actual) .. ")"
                )
            end
        end
        return table.concat(parts, "\n  ")
    end

    it("all four pass end-to-end through the real HUD buttons", function()
        for _, name in ipairs(SCENARIOS) do
            local result = TestRunner.run(name)
            assert.are.equal(1, result.summary.total, name .. " matched no scenario")
            local res = result.results[1]
            assert.is_true(res.passed, name .. " failed:\n  " .. detail(res))
        end
    end)
end)

-- =========================================================
-- S25 Stage C: the D6 / D7 deploy-attachment scenarios (contract G4, item 6).
--
-- SIBLING describe, same reason as the blocks above: describe("TestRunner")
-- swaps TestRunner._tests for an empty table and nils _G.State.
--
-- Only ONE of the three can be RUN here. s25ui.deploy_swap_decline drives
-- onDecisionBtn1 / onDecisionBtn2, which ui.lua defines (required at file scope
-- above), so its result below is the real outcome of the scenario. The other
-- two drive onUnitTargetClick, which lives in main.lua and no spec loads --
-- they are asserted for registration only, exactly like every other s21ui
-- scenario in this file, and they run for real in TTS via `run_test all`.
--
-- Deliberately NOT papered over with a hand-rolled onUnitTargetClick: a
-- stand-in would make the Target-click assertions measure the stub instead of
-- main.lua's handler, which is the branch under test (spec/main_spec.lua owns
-- that half, above the action-phase guard).
-- =========================================================

describe("S25 Stage C deploy-attachment scenarios", function()
    local RUNNABLE = "s25ui.deploy_swap_decline"
    local CLICK_ONLY = { "s25ui.deploy_equip_engaged", "s25ui.deploy_swap_exchange" }

    local saved_hook

    before_each(function()
        State.init()
        saved_hook = State._on_pending_decision
        State._on_pending_decision = function(d)
            UI_Decision.show(d)
        end
    end)

    after_each(function()
        State._on_pending_decision = saved_hook
    end)

    it("all three are registered", function()
        assert.is_not_nil(TestRunner._tests[RUNNABLE], RUNNABLE .. " is not registered")
        for _, name in ipairs(CLICK_ONLY) do
            assert.is_not_nil(TestRunner._tests[name], name .. " is not registered")
        end
    end)

    ---Everything a failed scenario reported, on one string.
    ---@param res table
    ---@return string
    local function detail(res)
        local parts = { tostring(res.error) }
        for _, a in ipairs(res.assertions or {}) do
            if not a.passed then
                table.insert(
                    parts,
                    tostring(a.label) .. " (expected " .. tostring(a.expected) .. ", got " .. tostring(a.actual) .. ")"
                )
            end
        end
        return table.concat(parts, "\n  ")
    end

    it("the swap decline path passes end-to-end through the real HUD buttons", function()
        local result = TestRunner.run(RUNNABLE)
        assert.are.equal(1, result.summary.total, RUNNABLE .. " matched no scenario")
        local res = result.results[1]
        assert.is_true(res.passed, RUNNABLE .. " failed:\n  " .. detail(res))
    end)
end)

-- =========================================================
-- S25 Stage C: the blind-bid (D12) and seat-cue scenarios.
--
-- SIBLING describe, same reason as the blocks above: describe("TestRunner")
-- swaps TestRunner._tests for an empty table and nils _G.State.
--
-- ALL THREE are runnable here. They drive onDecisionBtn1 (ui.lua, required at
-- file scope) and the real decision chain; none of them needs onObjectDrop or
-- onUnitTargetClick, which live in main.lua and no spec loads. So these
-- assertions are the real outcome of the scenarios, not "the name is in the
-- registry".
--
-- main.lua's State._on_pending_decision hook is installed here, as the other
-- two blocks do -- without a renderer nothing paints the seat badge, and the
-- seat-cue scenario would measure an absence rather than the feature.
-- =========================================================

describe("S25 Stage C blind-bid and seat-cue scenarios", function()
    local SCENARIOS = {
        "s25ui.blind_bid_contest",
        "s25ui.blind_bid_holder_prompt",
        "s25ui.seat_cue_handoff",
    }

    local saved_hook

    before_each(function()
        State.init()
        saved_hook = State._on_pending_decision
        State._on_pending_decision = function(d)
            UI_Decision.show(d)
        end
    end)

    after_each(function()
        State._on_pending_decision = saved_hook
    end)

    it("all three are registered", function()
        for _, name in ipairs(SCENARIOS) do
            assert.is_not_nil(TestRunner._tests[name], name .. " is not registered")
        end
    end)

    ---Everything a failed scenario reported, on one string.
    ---@param res table
    ---@return string
    local function detail(res)
        local parts = { tostring(res.error) }
        for _, a in ipairs(res.assertions or {}) do
            if not a.passed then
                table.insert(
                    parts,
                    tostring(a.label) .. " (expected " .. tostring(a.expected) .. ", got " .. tostring(a.actual) .. ")"
                )
            end
        end
        return table.concat(parts, "\n  ")
    end

    ---Run every blind-bid scenario and fail with whatever the first red one
    ---reported.
    local function run_all()
        for _, name in ipairs(SCENARIOS) do
            local result = TestRunner.run(name)
            assert.are.equal(1, result.summary.total, name .. " matched no scenario")
            local res = result.results[1]
            assert.is_true(res.passed, name .. " failed:\n  " .. detail(res))
        end
    end

    it("all three pass end-to-end through the real HUD buttons", function()
        run_all()
    end)

    -- THE SAME THREE, WITH THE REVEAL PAUSE ACTUALLY PAUSING.
    --
    -- This is the run that matters, and the one that did not exist. Bidding's
    -- D12 reveal defers its tail behind `Wait.time`, and spec/tts_mock.lua runs
    -- `Wait.time` inline by default -- which collapses the pause to zero width
    -- and makes "settled before the pause" and "settled after it"
    -- indistinguishable. So `s25ui.blind_bid_holder_prompt` was green here at
    -- 3555/0 and red in TTS at 106/1/107 ("forfeit hands initiative to the
    -- challenger", expected player2, actual player1), because the initiative
    -- transfer was sitting inside the deferred tail.
    --
    -- Nothing steps the queue: in the live VM the scenario's assertions run
    -- ~1.5 s BEFORE the tail does, so the honest model of that is a pause that
    -- never elapses within the scenario. `wait_reset()` afterwards drops the
    -- parked callback -- it belongs to this test -- and puts `Wait.time` back
    -- on its inline default even if an assertion above threw.
    it("all three still pass when the reveal pause is a real gap, as it is in TTS", function()
        _tts_mock.wait_time_defer(true)
        local ok, err = pcall(run_all)
        _tts_mock.wait_reset()
        assert.is_true(ok, tostring(err))
    end)
end)

-- =========================================================
-- S25 Stage D: the STANDEE scenarios.
--
-- SIBLING describe, same reason as the blocks above: describe("TestRunner")
-- swaps TestRunner._tests for an empty table and nils _G.State.
--
-- WHAT THESE SPECS ARE FOR, AND WHAT THEY ARE NOT.
--
-- The four s25std scenarios exist to be run IN TTS, against real shipped
-- models. Nothing here can substitute for that: a busted host has no Miniature
-- Pool, no model script to answer `onSave`, and no way to observe that a live
-- standee reports `obj.type == "Generic"` (the Stage D discovery that made the
-- claim reachable at all). What the simulated table below DOES buy is the half
-- that was previously unprovable without a push: that the scenario bodies are
-- correct Lua, that they drive the REAL Bridge / HudCompat code (the tray-slot
-- allocator, take_standee_from_pool's callback contract, resync_health's
-- readable gate) to the assertions they claim, and -- the part that matters
-- most for a `run_test all` pass -- that they put every borrowed model back
-- into the pool on the failure path as well as the success path.
--
-- Two of the four cannot be run here at all: they drive onUnitActivateClick,
-- which lives in main.lua and no spec in this file loads. Requiring main.lua
-- HERE is not an option -- "s21ui_env hot-seat sandboxing" above depends on
-- s21ui.hazard_lethal_drop_move throwing headless for exactly that reason and
-- asserts `passed == false`. A separate probe spec file that requires main.lua
-- at file scope (the shape spec/main_spec.lua already uses) would run them.
-- =========================================================

describe("S25 Stage D standee scenarios", function()
    local SCENARIOS = {
        "s25std.summon_claims_a_real_standee",
        "s25std.defeat_returns_the_model_and_the_card",
        "s25std.pool_sources_a_model_for_a_skip_seekers_seat",
        "s25std.resync_health_reports_a_scriptless_bind_as_unresolved",
    }

    before_each(function()
        State.init()
    end)

    ---Everything a failed scenario reported, on one string.
    ---@param res table
    ---@return string
    local function detail(res)
        local parts = { tostring(res.error) }
        for _, a in ipairs(res.assertions or {}) do
            if not a.passed then
                table.insert(
                    parts,
                    tostring(a.label) .. " (expected " .. tostring(a.expected) .. ", got " .. tostring(a.actual) .. ")"
                )
            end
        end
        return table.concat(parts, "\n  ")
    end

    -- =====================================================
    -- A simulated physical table.
    --
    -- Deliberately NOT built on spec/tts_mock.lua's default object: that one
    -- answers getObjectFromGUID for ANY string, carries no `type`, and has no
    -- GMNotes accessors -- so Bridge.is_standee_object rejects everything and
    -- no claim, tray reservation or origin note can be exercised. This models
    -- the four things the standee layer actually reads: an object's type, its
    -- nickname, where it stands, and what its GMNotes say.
    --
    -- takeObject's callback can be DEFERRED (`defer_take`), because that is
    -- what TTS does -- bridge.lua's own note reads "takeObject is
    -- ASYNCHRONOUS: the model does not exist ... until its callback fires".
    -- Both settings are run below, and the pool-sourcing scenario is written
    -- to assert something real either way.
    --
    -- setPositionSmooth is RECORDED, not applied, for the same fidelity
    -- reason: TTS lerps, so a caller reading getPosition() in the same exec
    -- still sees the old spot. Anything a scenario asserts about a smooth
    -- move would be a lie here and a lie in TTS.
    -- =====================================================
    local function simulate_table(opts)
        opts = opts or {}
        local POOL = Config.GUIDS.miniature_pool
        local sim = { world = {}, order = {}, contents = {}, pending = {}, health = {}, script_live = {} }

        local function printed_health(nickname)
            local stripped = nickname:gsub("%s+%d+$", "")
            local canonical = Bridge.STANDEE_NAME_ALIASES[stripped] or stripped
            local card = CARD_DB[canonical]
            local hp = card and card.stats and card.stats.health
            return type(hp) == "number" and hp or 5
        end

        ---@param guid string
        ---@param nickname string
        ---@param script_live boolean|nil false models the measured TTS quirk:
        ---  a freshly taken mini's per-model script is not attached for a
        ---  frame, so obj.call answers nothing while every native accessor
        ---  works. sim.attach_scripts() turns them all on, standing in for the
        ---  frame passing.
        local function new_model(guid, nickname, script_live)
            local hp = printed_health(nickname)
            sim.health[guid] = { current = hp, max = hp }
            sim.script_live[guid] = script_live ~= false
            local o
            o = {
                type = "Generic",
                position = { x = 0, y = 0, z = 0 },
                rotation = { x = 0, y = 0, z = 0 },
                notes = "",
                buttons = {},
                locked = false,
                getGUID = function()
                    return guid
                end,
                getName = function()
                    return nickname
                end,
                getNickname = function()
                    return nickname
                end,
                getPosition = function()
                    return { x = o.position.x, y = o.position.y, z = o.position.z }
                end,
                setPosition = function(p)
                    o.position = { x = p.x or p[1], y = p.y or p[2], z = p.z or p[3] }
                end,
                setPositionSmooth = function(p)
                    o.smooth_target = { x = p.x or p[1], y = p.y or p[2], z = p.z or p[3] }
                end,
                getRotation = function()
                    return { x = o.rotation.x, y = o.rotation.y, z = o.rotation.z }
                end,
                setRotation = function(r)
                    o.rotation = { x = r.x or r[1] or 0, y = r.y or r[2] or 0, z = r.z or r[3] or 0 }
                end,
                setLock = function(v)
                    o.locked = v and true or false
                end,
                getLock = function()
                    return o.locked
                end,
                getGMNotes = function()
                    return o.notes
                end,
                setGMNotes = function(v)
                    o.notes = tostring(v)
                end,
                getButtons = function()
                    return o.buttons
                end,
                createButton = function(b)
                    b.index = #o.buttons
                    table.insert(o.buttons, b)
                end,
                removeButton = function(i)
                    table.remove(o.buttons, i + 1)
                    for n, b in ipairs(o.buttons) do
                        b.index = n - 1
                    end
                end,
                call = function(fn, args)
                    -- The whole point of the flag: an object with no live
                    -- script answers NOTHING, so both the read and the write
                    -- go nowhere. Modelled as a zero-return, which is what
                    -- MoonSharp does (HudCompat.read_health's {f()} capture
                    -- exists for exactly that).
                    if not sim.script_live[guid] then
                        return
                    end
                    local h = sim.health[guid]
                    if fn == "onSave" then
                        return "HP:" .. guid
                    elseif fn == "ModifyHealth" then
                        h.current = math.max(0, h.current + (args and args.amount or 0))
                    elseif fn == "ModifyMaxHealth" then
                        h.max = math.max(0, h.max + (args and args.amount or 0))
                    end
                    return nil
                end,
            }
            return o
        end

        ---A real object that resolves and has no HP bar: the resync_health
        ---scenario's second unit binds to one of these.
        local function new_card(guid, nickname)
            return {
                type = "Card",
                getGUID = function()
                    return guid
                end,
                getName = function()
                    return nickname
                end,
                getNickname = function()
                    return nickname
                end,
                getPosition = function()
                    return { x = 0, y = 1, z = 0 }
                end,
                setPosition = function() end,
                setPositionSmooth = function() end,
                getRotation = function()
                    return { x = 0, y = 0, z = 0 }
                end,
                setRotation = function() end,
                setLock = function() end,
                getGMNotes = function()
                    return ""
                end,
                setGMNotes = function() end,
                getButtons = function()
                    return {}
                end,
                createButton = function() end,
                removeButton = function() end,
                call = function()
                    return nil
                end,
            }
        end

        local function spawn(obj)
            sim.world[obj.getGUID()] = obj
            table.insert(sim.order, obj)
        end

        local bag = {
            type = "Bag",
            getGUID = function()
                return POOL
            end,
            getName = function()
                return "Miniature Pool"
            end,
            getPosition = function()
                return { x = 0, y = 1, z = 30 }
            end,
            getObjects = function()
                local out = {}
                for _, e in ipairs(sim.contents) do
                    table.insert(out, { guid = e.guid, name = "Custom_Model", nickname = e.nickname })
                end
                return out
            end,
            takeObject = function(params)
                local idx = nil
                for i, e in ipairs(sim.contents) do
                    if e.guid == params.guid then
                        idx = i
                        break
                    end
                end
                if not idx then
                    return nil
                end
                local entry = table.remove(sim.contents, idx)
                -- `dead_script_on_take` is the MEASURED TTS behaviour, not a
                -- pessimisation: a mini taken out of the Miniature Pool in
                -- this exec exists and enumerates at once, but its per-model
                -- script is not attached until the next frame, so obj.call
                -- answers nothing. Off by default so the pre-existing
                -- scenarios keep exercising the readable path.
                local obj = new_model(entry.guid, entry.nickname, not opts.dead_script_on_take)
                if params.position then
                    obj.setPosition(params.position)
                end
                if params.rotation then
                    obj.setRotation(params.rotation)
                end
                spawn(obj)
                local cb = params.callback_function
                if cb then
                    if opts.defer_take then
                        table.insert(sim.pending, function()
                            cb(obj)
                        end)
                    else
                        cb(obj)
                    end
                end
                return obj
            end,
            putObject = function(obj)
                local guid = obj.getGUID()
                sim.world[guid] = nil
                for i = #sim.order, 1, -1 do
                    if sim.order[i].getGUID() == guid then
                        table.remove(sim.order, i)
                    end
                end
                table.insert(sim.contents, { guid = guid, nickname = obj.getName() })
                return true
            end,
        }

        for _, e in ipairs(opts.minis or {}) do
            table.insert(sim.contents, { guid = e.guid, nickname = e.nickname })
        end

        ---RESIDENT models: standees already standing in a model tray before
        ---this exec began, which is what a board that has been through seeker
        ---unpacking has ~27 of. They differ from a bag mini in the one way
        ---that matters -- their script is live, so their HP bar answers -- and
        ---in what teardown owes them: a resident belongs to the table and must
        ---go back where it stood, never into the bag.
        ---
        ---Parked exactly at the tray slot their own origin GMNote names, so
        ---Bridge's placement ranking scores them 1 ("idle in the tray") and the
        ---claim scan prefers them, as it does in TTS.
        sim.residents = {}
        for i, e in ipairs(opts.residents or {}) do
            local grid = Bridge.STANDEE_POOL_GRID[e.owner or "player1"]
            local slot = {
                x = grid.start[1] + ((i - 1) % grid.columns) * grid.dx,
                y = grid.start[2],
                z = grid.start[3] + math.floor((i - 1) / grid.columns) * grid.dz,
            }
            -- script_live = false models a resident whose model script does not
            -- answer onSave at all: it must be REJECTED as a borrow candidate,
            -- not mistaken for a readable bar.
            local obj = new_model(e.guid, e.nickname, e.script_live ~= false)
            obj.setPosition(slot)
            obj.setGMNotes(string.format("origin:%.3f,%.3f,%.3f", slot.x, slot.y, slot.z))
            spawn(obj)
            table.insert(sim.residents, { guid = e.guid, nickname = e.nickname, slot = slot })
        end

        spawn(new_card("simcard1", "A Loose Card"))

        _G.getObjectFromGUID = function(guid)
            if guid == POOL then
                return bag
            end
            return sim.world[guid]
        end
        _G.getAllObjects = function()
            local out = {}
            for _, o in ipairs(sim.order) do
                table.insert(out, o)
            end
            return out
        end

        local saved_decode = _G.JSON.decode
        _G.JSON.decode = function(str)
            local guid = type(str) == "string" and str:match("^HP:(.+)$") or nil
            local h = guid and sim.health[guid]
            if h then
                return { state = { health = { current = h.current, max = h.max } } }
            end
            return saved_decode(str)
        end

        ---Fire every deferred takeObject callback, oldest first.
        function sim.step()
            local queued = sim.pending
            sim.pending = {}
            for _, fn in ipairs(queued) do
                fn()
            end
        end

        ---How many minis are back in the bag.
        function sim.in_bag()
            return #sim.contents
        end

        ---The live wrapper for a GUID, or nil once it has been bagged.
        ---@param guid string
        function sim.object(guid)
            return sim.world[guid]
        end

        ---What a model's HP bar currently reads.
        ---@param guid string
        ---@return integer|nil current
        ---@return integer|nil max
        function sim.bar(guid)
            local h = sim.health[guid]
            if not h then
                return nil, nil
            end
            return h.current, h.max
        end

        sim.bag = bag
        return sim
    end

    -- Real CARD_DB names, so every CARD_DB lookup the scenarios do is a real
    -- one. Dead-at-Arms is a basic Fallen unit (Necromancy's legal pool);
    -- Footman is the negative control that must never be chosen for it. The
    -- " 2" copy is listed FIRST so a scenario that picks by bag order rather
    -- than by the documented lowest-nickname rule is visible.
    local function default_minis()
        return {
            { guid = "simmini2", nickname = "Dead-at-Arms 2" },
            { guid = "simmini1", nickname = "Dead-at-Arms 1" },
            { guid = "simmini3", nickname = "Footman 1" },
        }
    end

    it("all four are registered, tagged and described", function()
        for _, name in ipairs(SCENARIOS) do
            local entry = TestRunner._tests[name]
            assert.is_not_nil(entry, name .. " is not registered")
            assert.is_true(#entry.description > 0, name .. " has no description")
            local tagged = false
            for _, t in ipairs(entry.tags) do
                if t == "s25std" then
                    tagged = true
                end
            end
            assert.is_true(tagged, name .. " is missing the s25std tag, so `run_test @s25std` would skip it")
        end
    end)

    ---@param name string
    ---@param sim table
    local function run_against(name, sim)
        local result = TestRunner.run(name)
        assert.are.equal(1, result.summary.total, name .. " matched no scenario")
        local res = result.results[1]
        assert.is_true(res.passed, name .. " failed:\n  " .. detail(res))
        assert.are.equal(3, sim.in_bag(), name .. " left a borrowed model out of the Miniature Pool")
    end

    it("pool sourcing passes against a simulated table (callback inline)", function()
        local sim = simulate_table({ minis = default_minis() })
        run_against("s25std.pool_sources_a_model_for_a_skip_seekers_seat", sim)
    end)

    it("pool sourcing passes when takeObject defers its callback, as TTS does", function()
        local sim = simulate_table({ minis = default_minis(), defer_take = true })
        run_against("s25std.pool_sources_a_model_for_a_skip_seekers_seat", sim)
    end)

    it("resync_health passes against a simulated table", function()
        local sim = simulate_table({ minis = default_minis() })
        run_against("s25std.resync_health_reports_a_scriptless_bind_as_unresolved", sim)
    end)

    -- THE CLEANUP CONTRACT, ON THE FAILURE PATH.
    --
    -- This is the assertion the whole sandbox exists for. A scenario that
    -- borrows a real shipped mini and then throws must STILL put it back: a
    -- model left standing is scored "on the battlefield" by
    -- Bridge.claim_standee_for_card's placement ranking, so every later claim
    -- in the same `run_test all` deprioritises it -- and the pool is finite.
    -- Broken from the OUTSIDE (HudCompat.resync_health throws) rather than by
    -- editing the body, so what is measured is the wrapper's guarantee and not
    -- the body's good behaviour.
    it("a scenario that throws mid-body still returns every borrowed model", function()
        local sim = simulate_table({ minis = default_minis() })
        local saved_resync = HudCompat.resync_health
        HudCompat.resync_health = function()
            error("PROBE_RESYNC_EXPLODED")
        end
        local result = TestRunner.run("s25std.resync_health_reports_a_scriptless_bind_as_unresolved")
        HudCompat.resync_health = saved_resync
        local res = result.results[1]
        assert.is_false(res.passed, "precondition: the probe must actually break the scenario")
        assert.are.equal(
            3,
            sim.in_bag(),
            "a throwing scenario stranded a borrowed model on the table -- it would be scored 'on the "
                .. "battlefield' by every later claim in the same run_test all pass"
        )
    end)

    -- =====================================================
    -- THE RESIDENT ROUTE, and the measured TTS quirk that forced it.
    --
    -- 2026-08-08, twice on the SAME object in two consecutive execs:
    --
    --   pool.takeObject{ guid = g, ... }
    --   HudCompat.read_health(returned_obj)   --> nil, nil
    --   -- a moment later, same object
    --   HudCompat.read_health(obj)            --> 8, 8
    --
    -- A freshly taken mini's per-model script is not attached for a frame. The
    -- object exists immediately -- it resolves by GUID, enumerates, and answers
    -- every native accessor -- but obj.call answers nothing, and every HP read
    -- and write in this engine goes through obj.call. A resident model
    -- (`Twinblades Skirmisher 3`, 21a55e, standing in a tray since seeker
    -- unpacking) answers at once.
    --
    -- A TestRunner body is synchronous and cannot wait a frame out, so the
    -- sandbox prefers a resident model and reports `rec.readable` when it could
    -- not get one. These three tests pin the three consequences: the resident
    -- is used and put BACK (never bagged), the unreadable case skips loudly
    -- instead of failing, and the resident still goes home when the body
    -- throws.
    --
    -- Nicknamed " 7" so it cannot be confused with the bag's own
    -- "Dead-at-Arms 1"/" 2"; Bridge.standee_name_matches strips the suffix
    -- either way.
    -- =====================================================
    local function resident_dead_at_arms()
        return { { guid = "simres1", nickname = "Dead-at-Arms 7", owner = "player1" } }
    end

    it("resync_health borrows the RESIDENT model, not one from the bag, and puts it back where it stood", function()
        -- dead_script_on_take is what makes this a test of the PREFERENCE and
        -- not just of the plumbing: with the bag's minis unreadable, taking
        -- one would force the scenario down its skip path, so a run that
        -- reaches its real assertions can only have used the resident.
        local sim = simulate_table({
            minis = default_minis(),
            residents = resident_dead_at_arms(),
            dead_script_on_take = true,
        })
        local result = TestRunner.run("s25std.resync_health_reports_a_scriptless_bind_as_unresolved")
        local res = result.results[1]
        assert.is_true(res.passed, "the resident-model run failed:\n  " .. detail(res))
        for _, a in ipairs(res.assertions or {}) do
            assert.is_nil(
                type(a.label) == "string" and a.label:find("^SKIPPED") or nil,
                "the sandbox took a mini out of the bag while a readable resident was standing right there, so "
                    .. "the scenario skipped its own subject: "
                    .. tostring(a.label)
            )
        end
        assert.are.equal(3, sim.in_bag(), "nothing should have left the bag at all")

        local home = sim.residents[1]
        assert.is_not_nil(
            sim.object("simres1"),
            "the resident was BAGGED -- that deletes a shipped model from the table for good"
        )
        local pos = sim.object("simres1").getPosition()
        assert.is_true(
            math.abs(pos.x - home.slot.x) < 0.001 and math.abs(pos.z - home.slot.z) < 0.001,
            "the resident was left off its tray slot"
        )
        assert.are.equal(
            0,
            sim.object("simres1").getRotation().y,
            "the resident kept the sandbox's pre-claim yaw -- env.borrow turns it to the OPPOSITE facing so a "
                .. "claim's own write is observable, and teardown owes it the original back"
        )
        local current, max = sim.bar("simres1")
        assert.are.equal(10, current, "the resident's HP bar was left on the test's drifted number")
        assert.are.equal(10, max, "and its max must not have moved at all")
    end)

    ---Assert a run passed and recorded a loud, reasoned skip.
    ---@param res table
    ---@param why string
    local function assert_skipped_loudly(res, why)
        assert.is_true(res.passed, why .. ":\n  " .. detail(res))
        local skipped = nil
        for _, a in ipairs(res.assertions or {}) do
            if type(a.label) == "string" and a.label:find("^SKIPPED") then
                skipped = a.label
            end
        end
        assert.is_not_nil(skipped, "the scenario skipped silently -- the reason has to travel with the result")
    end

    it("skips loudly, and still passes, when the only model available has no live script yet", function()
        local sim = simulate_table({ minis = default_minis(), dead_script_on_take = true })
        local result = TestRunner.run("s25std.resync_health_reports_a_scriptless_bind_as_unresolved")
        assert_skipped_loudly(
            result.results[1],
            "an unreadable bar is a fact about the BOARD (no resident model to borrow), not an engine bug -- "
                .. "the scenario must not report a red for it"
        )
        assert.are.equal(
            3,
            sim.in_bag(),
            "the unreadable mini was still taken out of the bag, so it still has to go back"
        )
    end)

    it("a resident whose script does not answer is rejected, not mistaken for a readable bar", function()
        local sim = simulate_table({
            minis = default_minis(),
            residents = { { guid = "simres1", nickname = "Dead-at-Arms 7", owner = "player1", script_live = false } },
            dead_script_on_take = true,
        })
        local result = TestRunner.run("s25std.resync_health_reports_a_scriptless_bind_as_unresolved")
        assert_skipped_loudly(
            result.results[1],
            "a resident that cannot answer onSave is no better than a bag mini: taking it would put the "
                .. "scenario's whole subject -- readable bar vs unreadable one -- on an object with neither"
        )
        assert.are.equal(3, sim.in_bag(), "the fallback mini still has to go back into the bag")
        assert.is_not_nil(sim.object("simres1"), "and the rejected resident must not have been disturbed at all")
    end)

    it("a throwing body sends the RESIDENT home too, and still never bags it", function()
        local sim = simulate_table({ minis = default_minis(), residents = resident_dead_at_arms() })
        local saved_resync = HudCompat.resync_health
        HudCompat.resync_health = function()
            error("PROBE_RESYNC_EXPLODED")
        end
        local result = TestRunner.run("s25std.resync_health_reports_a_scriptless_bind_as_unresolved")
        HudCompat.resync_health = saved_resync
        assert.is_false(result.results[1].passed, "precondition: the probe must actually break the scenario")

        assert.is_not_nil(sim.object("simres1"), "the throw path bagged the resident instead of parking it")
        assert.are.equal(
            0,
            sim.object("simres1").getRotation().y,
            "the throw path left the resident facing the way the sandbox turned it"
        )
        assert.are.equal(3, sim.in_bag(), "and nothing else went missing from the pool")
    end)
end)

-- =========================================================
-- S67 review B-1 / M-1: a scenario gives back the live session's per-SEAT
-- Reaction-prompts preference -- and does NOT rewind the game epoch.
--
-- State.restore_snapshot deliberately keeps the CURRENT swift_prompts
-- (state.lua _deserialize_keeping_hot_seat), and State.init() -- inside every
-- sandbox's reset_to_test_state -- sets both seats ON and mints epoch + 1. So
-- before the fix every env-wrapped scenario forced both live seats ON, and the
-- two S32 scenarios INVERTED a live table's choice (P1 OFF / P2 ON came out
-- P1 ON / P2 OFF). The epoch moving forward is CORRECT and stays: it is a
-- monotonic guard, and rewinding it would let a sandbox's stale deferred tails
-- pass State.epoch_guard in the next real game (session-owner ruling, round 2).
--
-- Seeded value is the ASYMMETRIC one on purpose: P1 OFF / P2 ON is the one
-- State.init() can never produce, so a restore that is missing reads red.
-- =========================================================

describe("S67 B-1: a scenario gives back the live seats' swift_prompts and never rewinds the epoch", function()
    local SEEDED_EPOCH = 4242
    local saved_hook

    before_each(function()
        State.init()
        -- The REAL decision hook is installed by main.lua's onLoad, which this
        -- file does not load; the S67 bodies that raise a prompt need a renderer.
        saved_hook = State._on_pending_decision
        State._on_pending_decision = function(d)
            return UI_Decision.show(d)
        end
        State.players.player1.swift_prompts = false
        State.players.player2.swift_prompts = true
        State._game_epoch = SEEDED_EPOCH
    end)

    after_each(function()
        State._on_pending_decision = saved_hook
    end)

    local function assert_given_back(name)
        assert.is_false(
            State.players.player1.swift_prompts,
            name .. " switched P1's reaction prompts back ON -- the seat had asked not to be interrupted"
        )
        assert.is_true(
            State.players.player2.swift_prompts,
            name .. " changed P2's reaction prompts -- P2 is never offered a reaction again until they notice"
        )
        -- The epoch is a MONOTONIC guard and must NEVER be rewound (session-owner
        -- ruling, S67 round 2): each sandbox State.init() stamps its deferred
        -- tails with e+1 and the next real State.init() (PLAY AGAIN) also mints
        -- e+1, so a rewound epoch lets a stale test tail pass State.epoch_guard
        -- and run against the new game. Every scenario here runs State.init()
        -- (the env wrappers' reset_to_test_state; state.init itself), so the
        -- epoch must have moved strictly FORWARD.
        assert.is_true(
            (State._game_epoch or 0) > SEEDED_EPOCH,
            name .. " rewound (or never advanced) the game epoch: " .. tostring(State._game_epoch)
        )
    end

    ---A ctx with the same assertion surface TestRunner._execute builds, recording
    ---the labels of the failed ones. Used to call a scenario's wrapped fn DIRECTLY,
    ---so the env WRAPPER's restore is the only thing under test (_execute's
    ---backstop is not in the path).
    local function make_ctx()
        local ctx = { failed = {} }
        local function rec(ok, label)
            if not ok then
                table.insert(ctx.failed, tostring(label))
            end
        end
        ctx.assert_eq = function(a, e, l)
            rec(a == e, l)
        end
        ctx.assert_true = function(v, l)
            rec(v == true, l)
        end
        ctx.assert_false = function(v, l)
            rec(v == false, l)
        end
        ctx.assert_nil = function(v, l)
            rec(v == nil, l)
        end
        ctx.assert_gt = function(a, t, l)
            rec(a > t, l)
        end
        ctx.assert_contains = function(t, v, l)
            local ok = false
            for _, x in ipairs(t) do
                if x == v then
                    ok = true
                end
            end
            rec(ok, l)
        end
        return ctx
    end

    -- Every row here PASSES headless (measured), so `passed` is at risk too:
    -- A1 (s67a_env), A2 and A3 (s21ui_env), one s21.* (s21_env), and one
    -- unwrapped scenario that calls State.init() itself (_execute's backstop).
    for _, name in ipairs({
        "s32.defeat_with_reactions_off_hot_seat",
        "s32.reaction_toggle_click",
        "s28.ward_default_target_click",
        "s21.hazardous_lethal_defeats",
        "state.init",
    }) do
        it(name .. " through TestRunner.run", function()
            assert.is_not_nil(TestRunner._tests[name], "precondition: " .. name .. " is registered")
            local row = TestRunner.run(name).results[1]
            assert.is_true(row.passed, name .. " must pass headless -- got: " .. tostring(row.error))
            assert_given_back(name)
        end)
    end

    -- The wrappers themselves, without _execute: each env wrapper must give the
    -- fields back on its own (and BEFORE the body's rethrow, see the next spec).
    for _, name in ipairs({
        "s32.defeat_with_reactions_off_hot_seat", -- s67a_env
        "s32.reaction_toggle_click", -- s21ui_env
        "s21.hazardous_lethal_defeats", -- s21_env
    }) do
        it(name .. " -- its env wrapper gives the fields back by itself", function()
            local ctx = make_ctx()
            local ok, err = pcall(TestRunner._tests[name].fn, ctx)
            assert.is_true(ok, name .. " threw: " .. tostring(err))
            assert.are.same({}, ctx.failed, name .. " recorded failed assertions")
            assert_given_back(name)
        end)
    end

    -- s21ui.* bodies drive main.lua's HUD globals, which this file does not load,
    -- so they always throw here: that is the rethrow path, and the wrapper's
    -- restore must have run before it.
    it("s21ui.hazard_lethal_drop_move -- a THROWING body still gives the fields back", function()
        local ctx = make_ctx()
        local ok = pcall(TestRunner._tests["s21ui.hazard_lethal_drop_move"].fn, ctx)
        assert.is_false(ok, "precondition: this body throws headless (no main.lua)")
        assert_given_back("s21ui.hazard_lethal_drop_move")
    end)

    -- Re-review N-4: the same restore-before-rethrow ordering, fenced for the
    -- other two wrappers. Both bodies pass headless, so a throw is injected at
    -- their first unit seed (State.add_test_unit runs only inside the body,
    -- after the wrapper's reset_to_test_state). _tts_mock.restore puts it back.
    for _, name in ipairs({
        "s21.hazardous_lethal_defeats", -- s21_env
        "s32.defeat_with_reactions_off_hot_seat", -- s67a_env
    }) do
        it(name .. " -- a THROWING body still gives the prompts back", function()
            State.add_test_unit = function()
                error("PROBE_BODY_THROWS")
            end
            local ctx = make_ctx()
            local ok, err = pcall(TestRunner._tests[name].fn, ctx)
            assert.is_false(ok, "precondition: the injected throw must reach the rethrow")
            assert.is_truthy(tostring(err):find("PROBE_BODY_THROWS", 1, true), "the BODY's error is the one re-raised")
            assert_given_back(name)
        end)
    end

    -- S67 fix round 2 (in-TTS 157/158). D3 casts through the card-drop door,
    -- which ARMS Bridge._pending_spell_drop; the cast's own resolution never
    -- consumes it because s21ui_env's Events.reset() dropped the bridge's
    -- on_spell_resolved listener. Left armed, it broke
    -- s41ui.legacy_deck_exits_move_the_real_card whenever that ran after D3.
    --
    -- D3 needs main.lua's door globals (onObjectDrop, onUnitActivateClick).
    -- This file must NOT load main.lua for good -- the s21ui.* bodies above rely
    -- on it being absent -- so it is loaded for this one example and every _G
    -- key it added or changed is put back afterwards. (_tts_mock.restore covers
    -- the engine module tables main.lua touches.)
    it("s35.thunderous_devastation_upgrade leaves no spell-drop capture armed", function()
        local before = {}
        for k, v in pairs(_G) do
            before[k] = v
        end
        local loaded_main = package.loaded["main"]
        local loaded_setup = package.loaded["setup"]
        local ok, err = pcall(function()
            require("setup")
            require("main")
            Bridge._pending_spell_drop = nil
            local row = TestRunner.run("s35.thunderous_devastation_upgrade").results[1]
            assert.is_true(
                row.passed,
                "precondition: D3 must pass with main.lua loaded -- got: " .. tostring(row.error)
            )
            assert.is_nil(
                Bridge._pending_spell_drop,
                "D3 left Bridge._pending_spell_drop armed -- the next scenario's cast sees a stale capture"
            )
            -- D runs under s67d_guarded, which used to REWIND the epoch too.
            assert_given_back("s35.thunderous_devastation_upgrade")
        end)
        for k in pairs(_G) do
            if before[k] == nil then
                _G[k] = nil
            end
        end
        for k, v in pairs(before) do
            if rawget(_G, k) ~= v then
                _G[k] = v
            end
        end
        package.loaded["main"] = loaded_main
        package.loaded["setup"] = loaded_setup
        if not ok then
            error(err, 0)
        end
    end)
end)
