-- S28 Stage A, task A1 — the swift completion contract.
--
-- Before this task `_swift_resolvers` was a file-local table with two dispatch
-- sites, and BOTH ran their tail (`close_out`) immediately after calling the
-- resolver. A swift resolver that suspended on player input therefore had its
-- caller's tail run underneath it: the card reached the discard and
-- `on_spell_resolved` fired while the resolver was still parked on a prompt.
-- There was no completion channel and no way for another module to even see
-- the table.
--
-- These specs pin the new contract:
--   * `SpellsSwift.resolve_swift_effect` is the ONE dispatch point;
--   * `resolver_done` is the FIFTH parameter, so `trigger_context` keeps slot 4
--     for the 13 resolvers that already declare it;
--   * returning `true` transfers ownership of the tail to the resolver;
--   * the tail runs EXACTLY once — a missing resolver must not strand the
--     caller, and a resolver that both returns `true` and calls `resolver_done`
--     (twice) must not double-discard.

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

describe("swift completion contract", function()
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

    local function give_spell(player_key, card_name, echo)
        table.insert(State.players[player_key].hand, card_name)
        State.players[player_key].echo = echo or 10
    end

    ---Swap a resolver out for the duration of one test.
    ---`_tts_mock.restore()` already refills `SpellsSwift`'s table fields one
    ---level deep, but the swap is undone explicitly so a failure inside the
    ---test cannot leave a stub behind for a `--shuffle` neighbour.
    local swapped = {}
    local function swap_resolver(effect, fn)
        assert.is_table(SpellsSwift._swift_resolvers)
        if swapped[effect] == nil then
            swapped[effect] = { original = SpellsSwift._swift_resolvers[effect] }
        end
        SpellsSwift._swift_resolvers[effect] = fn
    end

    after_each(function()
        for effect, entry in pairs(swapped) do
            if SpellsSwift._swift_resolvers then
                SpellsSwift._swift_resolvers[effect] = entry.original
            end
            swapped[effect] = nil
        end
    end)

    -- 🔴 S32 STAGE D: THE PROACTIVE HALF OF THIS FILE PROBES WITH Somber
    -- Surrender, NOT Endless Rage.
    --
    -- Endless Rage WAS reaction-only (`action_phase_any`), and after Stage D
    -- `Spells.can_play_spell` refuses a reaction-only swift unless its own
    -- window is open -- so every `Spells.play_spell` test below would have gone
    -- green against a cast that never happened, several of them by asserting an
    -- ABSENCE. S79 F1 (R28-h) made Endless Rage PROACTIVE, so the REACTIVE
    -- tests in this file now drive Curse of Lethargy instead: the same
    -- activation-start trigger (`enemy_activation_start`), the same
    -- `check_timing_window` door, and a resolver that reads trigger_context.
    --
    -- ⚠️ THE PROBE HAD TO CLEAR TWO BARS. It must be castable proactively AND
    -- its effect must be registered in `_swift_resolvers` -- otherwise
    -- `Spells.play_spell`'s override falls straight through to the original and
    -- these tests measure spells.lua's CHANNEL dispatcher under a file named for
    -- the swift completion contract. Brutal Outburst clears the first bar and
    -- fails the second, which is exactly the substitution to avoid.
    local PROACTIVE_SWIFT = "Somber Surrender"
    local PROACTIVE_EFFECT = "sacrifice_heal"

    local function assert_proactive_probe()
        local def = Spells.DEFINITIONS[PROACTIVE_SWIFT]
        assert.is_not_nil(def)
        assert.is_nil(def.timing, PROACTIVE_SWIFT .. " must be castable proactively")
        assert.are.equal(PROACTIVE_EFFECT, def.effect)
        assert.is_not_nil(
            SpellsSwift._swift_resolvers[PROACTIVE_EFFECT],
            "the probe must route through the SWIFT dispatch, or this file tests the channel one"
        )
    end

    local function in_list(list, name)
        for _, c in ipairs(list) do
            if c == name then
                return true
            end
        end
        return false
    end

    local function count_in_list(list, name)
        local n = 0
        for _, c in ipairs(list) do
            if c == name then
                n = n + 1
            end
        end
        return n
    end

    -- =========================================================
    -- 1. An async resolver owns the tail
    -- =========================================================

    describe("an async resolver (returns true)", function()
        it("holds the proactive dispatcher's tail until resolver_done is called", function()
            assert_proactive_probe()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", PROACTIVE_SWIFT, 10)

            local stashed = nil
            swap_resolver(PROACTIVE_EFFECT, function(_def, _targets, _pk, _ctx, resolver_done)
                stashed = resolver_done
                return true
            end)

            local resolved = 0
            Events.on("on_spell_resolved", function()
                resolved = resolved + 1
            end, { source_id = "s28_a1_resolved" })

            Spells.play_spell("player1", PROACTIVE_SWIFT, {})

            -- The resolver is still "waiting on the player": nothing downstream
            -- of it may have happened yet.
            assert.is_function(stashed)
            -- S138 (owner ruling): a resolving spell is out of the hand, so the
            -- held tail is read off the discard alone (it was read off the hand).
            assert.is_false(in_list(State.players.player1.hand, PROACTIVE_SWIFT))
            assert.is_false(in_list(State.players.player1.discard, PROACTIVE_SWIFT))
            assert.equals(0, resolved)

            stashed()

            assert.is_false(in_list(State.players.player1.hand, PROACTIVE_SWIFT))
            assert.is_true(in_list(State.players.player1.discard, PROACTIVE_SWIFT))
            assert.equals(1, resolved)
        end)

        it("holds the reactive dispatcher's tail until resolver_done is called", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            local ally = make_unit({ unit_id = "ally1", owner = "player2" })
            State.units[ally].exhausted = true
            give_spell("player2", "Curse of Lethargy", 10)

            local stashed = nil
            swap_resolver("curse_of_lethargy", function(_def, _targets, _pk, _ctx, resolver_done)
                stashed = resolver_done
                return true
            end)

            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    return { card_name = "Curse of Lethargy", targets = {} }
                end
                return nil
            end

            activate_unit(uid)

            assert.is_function(stashed)
            -- S138 (owner ruling): out of the hand while it resolves.
            assert.is_false(in_list(State.players.player2.hand, "Curse of Lethargy"))
            assert.is_false(in_list(State.players.player2.discard, "Curse of Lethargy"))

            stashed()

            assert.is_false(in_list(State.players.player2.hand, "Curse of Lethargy"))
            assert.is_true(in_list(State.players.player2.discard, "Curse of Lethargy"))
        end)
    end)

    -- =========================================================
    -- 2. A sync resolver keeps the tail, exactly once
    -- =========================================================

    it("runs the tail synchronously and once when the resolver returns nothing", function()
        assert_proactive_probe()
        local uid = make_unit({ unit_id = "u1", owner = "player1" })
        activate_unit(uid)
        give_spell("player1", PROACTIVE_SWIFT, 10)

        local calls = 0
        swap_resolver(PROACTIVE_EFFECT, function()
            calls = calls + 1
        end)

        local discards = 0
        Events.on("on_card_discarded", function(payload)
            if payload.card_name == PROACTIVE_SWIFT then
                discards = discards + 1
            end
        end, { source_id = "s28_a1_discarded" })

        Spells.play_spell("player1", PROACTIVE_SWIFT, {})

        assert.equals(1, calls)
        assert.equals(1, discards)
        assert.equals(1, count_in_list(State.players.player1.discard, PROACTIVE_SWIFT))
        assert.is_false(in_list(State.players.player1.hand, PROACTIVE_SWIFT))
    end)

    -- =========================================================
    -- 3. An unknown effect must not strand the caller
    -- =========================================================

    describe("an unknown effect", function()
        it("still runs the completion", function()
            local ran = 0
            SpellsSwift.resolve_swift_effect(
                { effect = "s28_no_such_effect" },
                "Nonexistent Swift",
                {},
                "player1",
                nil,
                function()
                    ran = ran + 1
                end
            )
            assert.equals(1, ran)
        end)

        it("keeps the diagnostic message the live test greps for", function()
            local said = {}
            _G.printToAll = function(msg)
                table.insert(said, msg)
            end

            SpellsSwift.resolve_swift_effect(
                { effect = "s28_no_such_effect" },
                "Nonexistent Swift",
                {},
                "player1",
                nil,
                function() end
            )

            assert.equals("[Engine] No swift resolver for: Nonexistent Swift (effect: s28_no_such_effect)", said[1])
        end)

        it("does not strand a reactive swift whose resolver has gone missing", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            local ally = make_unit({ unit_id = "ally1", owner = "player2" })
            State.units[ally].exhausted = true
            give_spell("player2", "Curse of Lethargy", 10)

            -- The membership test in check_timing_window reads DEFINITIONS, not
            -- the resolver table, so a def with no resolver is reachable here.
            assert.is_table(SpellsSwift._swift_resolvers)
            SpellsSwift._swift_resolvers.curse_of_lethargy = nil
            swapped.curse_of_lethargy = swapped.curse_of_lethargy or { original = nil }

            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    return { card_name = "Curse of Lethargy", targets = {} }
                end
                return nil
            end

            activate_unit(uid)

            -- The tail still ran: the card left hand for discard.
            assert.is_false(in_list(State.players.player2.hand, "Curse of Lethargy"))
            assert.is_true(in_list(State.players.player2.discard, "Curse of Lethargy"))
        end)
    end)

    -- =========================================================
    -- 4. A misbehaving resolver cannot double-run the tail
    -- =========================================================

    it("runs the tail exactly once when a resolver calls resolver_done twice", function()
        assert_proactive_probe()
        local uid = make_unit({ unit_id = "u1", owner = "player1" })
        activate_unit(uid)
        give_spell("player1", PROACTIVE_SWIFT, 10)

        swap_resolver(PROACTIVE_EFFECT, function(_def, _targets, _pk, _ctx, resolver_done)
            resolver_done()
            resolver_done()
            return true
        end)

        local discards = 0
        Events.on("on_card_discarded", function(payload)
            if payload.card_name == PROACTIVE_SWIFT then
                discards = discards + 1
            end
        end, { source_id = "s28_a1_discarded_twice" })

        Spells.play_spell("player1", PROACTIVE_SWIFT, {})

        assert.equals(1, discards)
        assert.equals(1, count_in_list(State.players.player1.discard, PROACTIVE_SWIFT))
    end)

    it("runs the tail exactly once when a resolver both completes and returns non-true", function()
        assert_proactive_probe()
        local uid = make_unit({ unit_id = "u1", owner = "player1" })
        activate_unit(uid)
        give_spell("player1", PROACTIVE_SWIFT, 10)

        swap_resolver(PROACTIVE_EFFECT, function(_def, _targets, _pk, _ctx, resolver_done)
            resolver_done()
            -- Returns nothing: the dispatcher will try to run the tail too.
        end)

        local discards = 0
        Events.on("on_card_discarded", function(payload)
            if payload.card_name == PROACTIVE_SWIFT then
                discards = discards + 1
            end
        end, { source_id = "s28_a1_discarded_both" })

        Spells.play_spell("player1", PROACTIVE_SWIFT, {})

        assert.equals(1, discards)
        assert.equals(1, count_in_list(State.players.player1.discard, PROACTIVE_SWIFT))
    end)

    -- =========================================================
    -- 5. trigger_context keeps slot 4 for the untouched resolvers
    -- =========================================================

    describe("argument slots", function()
        it("hands curse_of_lethargy its trigger_context in slot 4 and resolver_done in slot 5", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            local ally = make_unit({ unit_id = "ally1", owner = "player2" })
            State.units[ally].exhausted = true
            give_spell("player2", "Curse of Lethargy", 10)

            local seen = nil
            local original = SpellsSwift._swift_resolvers and SpellsSwift._swift_resolvers.curse_of_lethargy
            swap_resolver("curse_of_lethargy", function(def, targets, player_key, trigger_context, resolver_done)
                seen = {
                    player_key = player_key,
                    trigger_context = trigger_context,
                    resolver_done = resolver_done,
                }
                return original(def, targets, player_key, trigger_context, resolver_done)
            end)

            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    return { card_name = "Curse of Lethargy", targets = {} }
                end
                return nil
            end

            activate_unit(uid)

            assert.is_table(seen)
            assert.equals("player2", seen.player_key)
            assert.is_table(seen.trigger_context)
            assert.is_function(seen.resolver_done)
            -- The real resolver still ran under the wrapper: -1 AP.
            assert.equals(Config.AP_PER_ACTIVATION - 1, State.current_activation.ap)
        end)

        it("hands redirect_ranged a trigger_context it can actually write through", function()
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 0, 0 },
                stats = { acc = 3, pow = "4/2", rng = 10, spd = 4, def = 12, hp = 10 },
            })
            activate_unit(uid)
            local target = make_unit({
                unit_id = "t1",
                owner = "player2",
                health = 10,
                max_health = 10,
                position = { 5, 0, 0 },
            })
            local redirect = make_unit({
                unit_id = "r1",
                owner = "player2",
                health = 10,
                max_health = 10,
                -- S65 (CA-14): off the attacker's line to the original target -- units screen LoS now
                position = { 7, 0, 3 },
            })

            give_spell("player2", "Shifting Winds", 10)

            local slots = nil
            local original = SpellsSwift._swift_resolvers and SpellsSwift._swift_resolvers.redirect_ranged
            swap_resolver("redirect_ranged", function(def, targets, player_key, trigger_context, resolver_done)
                slots = { ctx = trigger_context, done = resolver_done }
                return original(def, targets, player_key, trigger_context, resolver_done)
            end)

            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    return { card_name = "Shifting Winds", targets = { redirect } }
                end
                return nil
            end

            Combat._die_override = 15
            local result_data
            Actions.perform_attack(uid, target, "ranged", function(r)
                result_data = r
            end)

            assert.is_true(result_data.valid)
            assert.is_table(slots)
            assert.is_table(slots.ctx)
            assert.is_function(slots.done)
            -- Slot 4 really was the live trigger context: the resolver wrote
            -- new_target_id into it and the attack followed the write.
            assert.equals(redirect, slots.ctx.new_target_id)
            assert.equals(10, State.units[target].health)
            assert.is_true(State.units[redirect].health < 10)
        end)
    end)

    -- =========================================================
    -- 6. The table is exported, by reference
    -- =========================================================

    describe("_swift_resolvers export", function()
        it("is reachable for a membership test", function()
            assert.is_table(SpellsSwift._swift_resolvers)
            assert.is_function(SpellsSwift._swift_resolvers.endless_rage)
            assert.is_function(SpellsSwift._swift_resolvers.prevent_damage)
            assert.is_nil(SpellsSwift._swift_resolvers.single_damage)
        end)

        it("is the SAME table the dispatchers read", function()
            assert_proactive_probe()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", PROACTIVE_SWIFT, 10)

            local called = false
            swap_resolver(PROACTIVE_EFFECT, function()
                called = true
            end)

            Spells.play_spell("player1", PROACTIVE_SWIFT, {})
            assert.is_true(called)
        end)

        it("is disjoint from Spells._resolvers", function()
            assert.is_table(Spells._resolvers)
            for effect in pairs(SpellsSwift._swift_resolvers) do
                assert.is_nil(
                    Spells._resolvers[effect],
                    "effect '" .. effect .. "' is in BOTH resolver tables; the two walks gate targets differently"
                )
            end
        end)
    end)
end)
