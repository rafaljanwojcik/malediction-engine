-- Phase 2H-48: CPS conversion of swift-reaction cancellation callsites.
--
-- Each scenario is run in two modes:
--   * "sync"  — uses State._decision_auto_resolver (existing test path,
--               must remain green after refactor).
--   * "async" — uses State._on_pending_decision to CAPTURE the decision
--               without driving it. The test then asserts that the
--               outer continuation has NOT yet fired (proving the engine
--               is actually CPS, not just sync-with-callback), drives
--               the captured decision, and asserts the continuation
--               then runs to completion with the same engine state as
--               the sync run.
--
-- Covers the 4 cancellation-reading callsites:
--   1. lua/effects/spells.lua channel spell_play counter window
--   2. lua/effects/spells_swift.lua proactive swift spell_play
--   3. lua/effects/spells_swift.lua nested counter-of-counter
--   4. lua/effects/spells_swift.lua chain re-check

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
require("phases")
require("effects.templates")
require("actions")
require("effects.spells")
require("effects.resolution")
require("effects.spells_swift")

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

describe("SpellsSwift CPS", function()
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

    -- Build a sync or async decision driver.
    --   responses: ordered list of swift_reaction responses.
    --     Each entry is either a table {card_name=..., targets=...} or
    --     the string "pass" (treated as nil, i.e. player declines).
    -- Returns: { drain(), pending_count() } for async mode.
    local function install_driver(mode, responses)
        -- Reset both hooks so state from a prior test doesn't leak.
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
        if mode == "sync" then
            local idx = 0
            State._decision_auto_resolver = function(decision)
                if decision.type ~= "swift_reaction" then
                    return nil
                end
                idx = idx + 1
                local r = responses[idx]
                if r == nil or r == "pass" then
                    return nil
                end
                return r
            end
            return {
                drain = function() end,
                pending_count = function()
                    return 0
                end,
            }
        else
            local queue = {}
            local idx = 0
            State._on_pending_decision = function(d)
                table.insert(queue, d)
            end
            return {
                drain = function()
                    while #queue > 0 do
                        local d = table.remove(queue, 1)
                        if d.type == "swift_reaction" then
                            idx = idx + 1
                            local r = responses[idx]
                            if r == nil or r == "pass" then
                                d.callback(nil)
                            else
                                d.callback(r)
                            end
                        else
                            d.callback(nil)
                        end
                    end
                end,
                pending_count = function()
                    return #queue
                end,
            }
        end
    end

    -- =========================================================
    -- Site 1: Spells.spell_play channel counter window
    -- =========================================================

    for _, mode in ipairs({ "sync", "async" }) do
        describe("channel counter window (" .. mode .. ")", function()
            it("Neutralizing Ward cancels a channel spell", function()
                local uid = make_unit({ unit_id = "u1", owner = "player1" })
                activate_unit(uid)
                local enemy = make_unit({ unit_id = "e1", owner = "player2", health = 10 })
                table.insert(State.players.player1.hand, "Twin Flames")
                State.players.player1.echo = 10
                table.insert(State.players.player2.hand, "Neutralizing Ward")
                State.players.player2.echo = 10

                local driver = install_driver(mode, { { card_name = "Neutralizing Ward" } })

                local play_done = false
                local play_result = nil
                Spells.play_spell("player1", "Twin Flames", { enemy }, function(r)
                    play_done = true
                    play_result = r
                end)

                if mode == "async" then
                    -- Engine must have suspended: continuation not yet fired.
                    assert.is_false(play_done)
                    assert.equals(1, driver.pending_count())
                    driver.drain()
                end

                assert.is_true(play_done)
                assert.is_true(play_result.valid)
                -- Channel was countered — no damage dealt.
                assert.equals(10, State.units[enemy].health)
                -- Twin Flames moved to discard.
                local in_discard = false
                for _, c in ipairs(State.players.player1.discard) do
                    if c == "Twin Flames" then
                        in_discard = true
                    end
                end
                assert.is_true(in_discard)
                -- Counter spell moved to discard.
                local counter_in_discard = false
                for _, c in ipairs(State.players.player2.discard) do
                    if c == "Neutralizing Ward" then
                        counter_in_discard = true
                    end
                end
                assert.is_true(counter_in_discard)
                -- Echo deducted on counter.
                assert.equals(7, State.players.player2.echo)
            end)

            it("passing on the counter window resolves the channel normally", function()
                local uid = make_unit({ unit_id = "u1", owner = "player1" })
                activate_unit(uid)
                local enemy = make_unit({ unit_id = "e1", owner = "player2", health = 10 })
                table.insert(State.players.player1.hand, "Twin Flames")
                State.players.player1.echo = 10
                table.insert(State.players.player2.hand, "Neutralizing Ward")
                State.players.player2.echo = 10

                local driver = install_driver(mode, { "pass" })

                local play_done = false
                Spells.play_spell("player1", "Twin Flames", { enemy }, function()
                    play_done = true
                end)

                if mode == "async" then
                    assert.is_false(play_done)
                    driver.drain()
                end

                assert.is_true(play_done)
                -- Channel resolved (Twin Flames dealt damage).
                assert.is_true(State.units[enemy].health < 10)
            end)

            it("no available counter falls through synchronously", function()
                local uid = make_unit({ unit_id = "u1", owner = "player1" })
                activate_unit(uid)
                local enemy = make_unit({ unit_id = "e1", owner = "player2", health = 10 })
                table.insert(State.players.player1.hand, "Twin Flames")
                State.players.player1.echo = 10
                -- Opponent has no counter in hand.

                local driver = install_driver(mode, {})

                local play_done = false
                Spells.play_spell("player1", "Twin Flames", { enemy }, function()
                    play_done = true
                end)

                -- Even in async mode, the fast-path (no available swifts) is sync.
                assert.is_true(play_done)
                assert.equals(0, driver.pending_count())
                -- Damage dealt.
                assert.is_true(State.units[enemy].health < 10)
            end)
        end)
    end

    -- =========================================================
    -- Site 2: SpellsSwift wrapper proactive swift counter window
    -- =========================================================

    -- 🔴 S32 STAGE D: THE PROBE IS Somber Surrender, NOT Ward of Valcaris.
    -- Site 2 is the PROACTIVE swift branch of the play_spell monkey-patch, so
    -- the probe has to clear two bars at once: its effect must be registered in
    -- `_swift_resolvers` (or the override falls through to the original and the
    -- cast never reaches site 2 at all), AND it must be castable proactively --
    -- which Ward of Valcaris no longer is, because can_play_spell now refuses a
    -- reaction-only swift outside its window. Somber Surrender clears both: no
    -- `timing` table, and `sacrifice_heal` is in `_swift_resolvers`. Its targets
    -- are positional {source, beneficiary, amount}, so "the spell resolved" reads
    -- as the source paying 5 and the beneficiary gaining 5 rather than as
    -- prevention. `assert_site_2_probe` below is the drift guard: a probe that
    -- silently stops routing through the swift dispatch would leave these tests
    -- green while measuring the CHANNEL path.
    local SITE2_PROBE = "Somber Surrender"

    local function assert_site_2_probe()
        local def = Spells.DEFINITIONS[SITE2_PROBE]
        assert.is_not_nil(def)
        assert.is_nil(def.timing, SITE2_PROBE .. " must be castable proactively")
        assert.is_not_nil(
            SpellsSwift._swift_resolvers[def.effect],
            SITE2_PROBE .. " must route through the SWIFT dispatch, or site 2 is not under test"
        )
    end
    for _, mode in ipairs({ "sync", "async" }) do
        describe("proactive swift counter window (" .. mode .. ")", function()
            it("Runefold Ward cancels a proactive swift", function()
                assert_site_2_probe()
                local uid = make_unit({ unit_id = "u1", owner = "player1" })
                activate_unit(uid)
                local src = make_unit({ unit_id = "a1", owner = "player1", health = 10, max_health = 10 })
                local ben = make_unit({ unit_id = "a2", owner = "player1", health = 3, max_health = 10 })
                table.insert(State.players.player1.hand, SITE2_PROBE)
                State.players.player1.echo = 10
                table.insert(State.players.player2.hand, "Runefold Ward")
                State.players.player2.echo = 10

                local driver = install_driver(mode, { { card_name = "Runefold Ward" } })

                local play_done = false
                Spells.play_spell("player1", SITE2_PROBE, { src, ben, "5" }, function()
                    play_done = true
                end)

                if mode == "async" then
                    assert.is_false(play_done)
                    driver.drain()
                end

                assert.is_true(play_done)
                -- Countered — the transfer never happened.
                assert.equals(10, State.units[src].health)
                assert.equals(3, State.units[ben].health)
                -- Runefold Ward echo deducted.
                assert.equals(6, State.players.player2.echo)
            end)

            it("passing lets the proactive swift resolve", function()
                assert_site_2_probe()
                local uid = make_unit({ unit_id = "u1", owner = "player1" })
                activate_unit(uid)
                local src = make_unit({ unit_id = "a1", owner = "player1", health = 10, max_health = 10 })
                local ben = make_unit({ unit_id = "a2", owner = "player1", health = 3, max_health = 10 })
                table.insert(State.players.player1.hand, SITE2_PROBE)
                State.players.player1.echo = 10
                table.insert(State.players.player2.hand, "Runefold Ward")
                State.players.player2.echo = 10

                local driver = install_driver(mode, { "pass" })

                local play_done = false
                Spells.play_spell("player1", SITE2_PROBE, { src, ben, "5" }, function()
                    play_done = true
                end)

                if mode == "async" then
                    assert.is_false(play_done)
                    driver.drain()
                end

                assert.is_true(play_done)
                -- Resolved: the source paid 5 and the beneficiary gained 5.
                assert.equals(5, State.units[src].health)
                assert.equals(8, State.units[ben].health)
            end)
        end)
    end

    -- =========================================================
    -- Site 3: Nested counter-of-counter (inside _play_reactive_swift)
    -- =========================================================

    for _, mode in ipairs({ "sync", "async" }) do
        describe("counter-of-counter (" .. mode .. ")", function()
            it("Player1 counters Player2's Neutralizing Ward, original channel resolves", function()
                local uid = make_unit({ unit_id = "u1", owner = "player1" })
                activate_unit(uid)
                local enemy = make_unit({ unit_id = "e1", owner = "player2", health = 10 })
                table.insert(State.players.player1.hand, "Twin Flames")
                table.insert(State.players.player1.hand, "Runefold Ward")
                State.players.player1.echo = 10
                table.insert(State.players.player2.hand, "Neutralizing Ward")
                State.players.player2.echo = 10

                -- Decision order:
                --   1. swift_reaction prompt to player2 → play Neutralizing Ward
                --   2. nested swift_reaction prompt to player1 → play Runefold Ward
                local driver = install_driver(mode, {
                    { card_name = "Neutralizing Ward" },
                    { card_name = "Runefold Ward" },
                })

                local play_done = false
                Spells.play_spell("player1", "Twin Flames", { enemy }, function()
                    play_done = true
                end)

                if mode == "async" then
                    assert.is_false(play_done)
                    driver.drain()
                end

                assert.is_true(play_done)
                -- Neutralizing Ward was countered by Runefold Ward, so
                -- Twin Flames resolved and dealt damage.
                assert.is_true(State.units[enemy].health < 10)
                -- Both counters discarded; both echo costs deducted.
                assert.equals(7, State.players.player2.echo) -- 10 - 3 (Neutralizing Ward)
                -- Player1 paid Twin Flames (2) and Runefold Ward (4) = 6 spent.
                assert.equals(4, State.players.player1.echo)
            end)
        end)
    end

    -- =========================================================
    -- Site 4: Chain re-check after a non-cancelling swift
    -- =========================================================

    -- The chain re-check at spells_swift.lua:935 re-opens the same
    -- timing window after a reactive swift resolves *without*
    -- cancelling the triggering effect. For the spell_play window
    -- there is no non-cancelling reactive swift in the catalog, but
    -- the chain code path itself still has to be CPS-safe — we test
    -- it by passing on the second prompt and verifying the engine
    -- correctly closes out the continuation.

    for _, mode in ipairs({ "sync", "async" }) do
        describe("chain re-check fast-path (" .. mode .. ")", function()
            it("after counter resolves, chain re-check finds nothing and finishes", function()
                local uid = make_unit({ unit_id = "u1", owner = "player1" })
                activate_unit(uid)
                local enemy = make_unit({ unit_id = "e1", owner = "player2", health = 10 })
                table.insert(State.players.player1.hand, "Twin Flames")
                State.players.player1.echo = 10
                table.insert(State.players.player2.hand, "Neutralizing Ward")
                State.players.player2.echo = 10

                local driver = install_driver(mode, { { card_name = "Neutralizing Ward" } })

                local play_done = false
                Spells.play_spell("player1", "Twin Flames", { enemy }, function()
                    play_done = true
                end)

                if mode == "async" then
                    assert.is_false(play_done)
                    driver.drain()
                    -- After draining the one swift_reaction, the chain
                    -- re-check (line 935) finds no further available
                    -- swifts and returns without prompting again.
                    assert.equals(0, driver.pending_count())
                end

                assert.is_true(play_done)
            end)
        end)
    end

    -- =========================================================
    -- §52 guard retained when no continuation provided
    -- =========================================================

    describe("§52 guard (no on_done + no auto-resolver)", function()
        it("legacy sync callers without auto-resolver bypass the prompt", function()
            -- Simulate the live path: no auto-resolver, no continuation
            -- provided, but a counter IS available. The §52 guard must
            -- still return responded=false so the channel resolves
            -- normally (no UI panel exists yet for swift_reaction).
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            table.insert(State.players.player2.hand, "Runefold Ward")
            State.players.player2.echo = 10

            State._decision_auto_resolver = nil
            State._on_pending_decision = nil

            local result = SpellsSwift.check_timing_window("spell_play", {
                player_key = "player1",
                card_name = "Twin Flames",
                card_type = "channel",
            })

            assert.is_false(result.responded)
            assert.is_nil(State.pending_decision)
        end)

        it("CPS callers (on_done provided) still get the prompt even without auto-resolver", function()
            -- This is the new behavior: when a continuation IS provided,
            -- the §52 guard no longer fires — the engine raises the
            -- swift_reaction decision so the UI can drive it.
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            table.insert(State.players.player2.hand, "Runefold Ward")
            State.players.player2.echo = 10

            State._decision_auto_resolver = nil
            local captured = nil
            State._on_pending_decision = function(d)
                captured = d
            end

            SpellsSwift.check_timing_window("spell_play", {
                player_key = "player1",
                card_name = "Twin Flames",
                card_type = "channel",
            }, function() end)

            assert.is_not_nil(captured)
            assert.equals("swift_reaction", captured.type)
        end)
    end)

    -- =========================================================
    -- Single-fire safety: continuations must not double-fire
    -- =========================================================

    describe("single-fire safety", function()
        it("Spells.play_spell callback fires exactly once on success", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            local enemy = make_unit({ unit_id = "e1", owner = "player2", health = 10 })
            table.insert(State.players.player1.hand, "Twin Flames")
            State.players.player1.echo = 10
            table.insert(State.players.player2.hand, "Neutralizing Ward")
            State.players.player2.echo = 10

            install_driver("sync", { { card_name = "Neutralizing Ward" } })

            local call_count = 0
            Spells.play_spell("player1", "Twin Flames", { enemy }, function()
                call_count = call_count + 1
            end)

            assert.equals(1, call_count)
        end)
    end)

    -- =========================================================
    -- Site 5: the Spell Immunity gate (S25 Stage E, gap 7)
    --
    -- The swift branch of the play_spell monkey-patch, and
    -- _play_reactive_swift, both now run Spells._filter_immune_targets
    -- before dispatching their resolver. That is a FIFTH place this path
    -- can suspend, and the first one that suspends on a prompt raised at
    -- the DEFENDER's seat rather than the responder's.
    --
    -- The async mode is the load-bearing half: it proves the engine really
    -- parks on the prompt (outer continuation not yet fired) instead of
    -- answering itself. The sync mode proves the auto-resolver path did not
    -- gain a second terminal — the same "exactly once" both modes owe.
    -- =========================================================

    for _, mode in ipairs({ "sync", "async" }) do
        describe("swift Spell Immunity gate (" .. mode .. ")", function()
            -- S32 Stage D: same probe swap as site 2, and for the same two
            -- reasons -- this site is the PROACTIVE swift branch of the
            -- monkey-patch, so the probe must be proactive AND registered in
            -- `_swift_resolvers`.
            local function seed_immune_probe()
                assert_site_2_probe()
                local uid = make_unit({ unit_id = "u1", owner = "player1" })
                activate_unit(uid)
                local src = make_unit({
                    unit_id = "a1",
                    owner = "player1",
                    health = 10,
                    max_health = 10,
                    skills = { { name = "Spell Immunity", level = 1 } },
                })
                local ben = make_unit({ unit_id = "a2", owner = "player1", health = 3, max_health = 10 })
                table.insert(State.players.player1.hand, SITE2_PROBE)
                State.players.player1.echo = 10
                State._decision_auto_resolver = nil
                State._on_pending_decision = nil
                if mode == "sync" then
                    State._decision_auto_resolver = function(decision)
                        if decision.type == "spell_immunity" then
                            return { ignore = true }
                        end
                        return nil
                    end
                end
                return src, ben
            end

            it("suspends on the immune target, then completes exactly once", function()
                local src, ben = seed_immune_probe()

                local calls = 0
                Spells.play_spell("player1", SITE2_PROBE, { src, ben, "5" }, function()
                    calls = calls + 1
                end)

                if mode == "async" then
                    -- The whole point: NOT answered inline.
                    assert.equals(0, calls)
                    assert.is_table(State.pending_decision)
                    assert.equals("spell_immunity", State.pending_decision.type)
                    State.resolve_decision({ ignore = true })
                end

                assert.equals(1, calls)
                -- Same engine state in both modes: the spell was ignored.
                assert.equals(10, State.units[src].health)
                assert.equals(3, State.units[ben].health)
                State._decision_auto_resolver = nil
            end)
        end)
    end
end)
