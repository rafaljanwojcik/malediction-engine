-- S35 Stage A, step 2 — Price of Devotion's bare `process_defeat`.
--
-- SCOPE NOTE (session owner's ruling, S35 fix round XD-10): despite the
-- stage-wide file name, this file covers STEP 2 (Price of Devotion) ONLY —
-- the other Stage A steps live in their feature-named spec files. Name kept
-- as-is to avoid rename churn.
--
-- The headline defect: the resolver defeated the sacrifice with a BARE
-- two-argument `Combat.process_defeat(sacrifice, nil)` — no completion — so
-- `async_ok` was false, the defeat had no continuations channel, and the
-- `enemy_defeated` window fired as the fire-and-forget 2-arg call that the §52
-- guard short-circuits: Back for More could never respond to a sacrifice. The
-- swift's own tail also ran underneath the still-unwinding defeat.
--
-- The fix is the sacrifice_heal/retribution template: 5th param
-- `resolver_done`, a one-shot `finish` latch, `process_defeat(sacrifice, nil,
-- finish)` and `return true` so the dispatcher leaves the tail to the defeat's
-- own completion.
--
-- ORDERING RULING (session owner, S35 Stage A — matches the S34 sacrifice_heal
-- ruling): WRITES FIRST, DEFEAT LAST. Prevention flag + restore + recover 5
-- land before the sacrifice's defeat is processed, so a Death Throes splash
-- from the sacrifice lands ON TOP of the healed value instead of being erased
-- by a restore that rewinds past it.
--
-- These specs drive the ASYNC damage arm (`Combat.apply_damage(v, n, ctx, cb)`)
-- that the existing sync-arm specs (spec/effects/spells_swift_spec.lua,
-- spec/s33_stage_de_spec.lua) leave untouched.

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

describe("S35 Stage A — Price of Devotion async defeat", function()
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
        -- Swallow renders; the specs answer via State.resolve_decision.
        State._on_pending_decision = function() end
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

    ---Spy on SpellsSwift.check_timing_window, recording argc (the bare-vs-CPS
    ---distinction `select("#", ...)` pins) — the s33_stage_de_spec shape.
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

    ---Seed the standard scenario: victim "v" on 4/10, sacrifice "friend"
    ---within 6", Price of Devotion in hand, echo to pay for it.
    local function seed(friend_opts)
        make_unit({ unit_id = "v", owner = "player1", position = { 0, 1, 0 }, health = 4, max_health = 10 })
        local opts = friend_opts or {}
        opts.unit_id = "friend"
        opts.owner = "player1"
        opts.position = opts.position or { 2, 1, 0 }
        opts.health = opts.health or 5
        opts.max_health = opts.max_health or 10
        make_unit(opts)
        table.insert(State.players.player1.hand, "Price of Devotion")
        State.players.player1.echo = 20
    end

    ---Answer the swift_reaction prompt with Price of Devotion, asserting the
    ---offer actually happened (a resolve into nothing is a vacuous test).
    local function answer_with_price_of_devotion()
        assert.is_table(State.pending_decision, "the ally_lethal_damage window never offered Price of Devotion")
        assert.are.equal("swift_reaction", State.pending_decision.type)
        State.resolve_decision({ card_name = "Price of Devotion", targets = { "v", "friend", 4 } })
    end

    it("holds the swift's tail until the sacrifice's defeat completes", function()
        seed()
        local captured = nil
        local saved_pd = Combat.process_defeat
        Combat.process_defeat = function(unit_id, killer_id, on_complete)
            captured = { unit_id = unit_id, killer_id = killer_id, on_complete = on_complete }
        end

        local done_count = 0
        Combat.apply_damage("v", 9, { source = "spell" }, function()
            done_count = done_count + 1
        end)
        answer_with_price_of_devotion()
        Combat.process_defeat = saved_pd

        assert.is_table(captured, "the resolver never processed the sacrifice's defeat")
        assert.are.equal("friend", captured.unit_id)
        assert.is_nil(captured.killer_id, "a sacrifice has no killer")
        assert.is_function(captured.on_complete, "process_defeat ran bare (2-arg) — the defeat cannot suspend")
        assert.are.equal(0, done_count, "the damage tail ran underneath the sacrifice's still-open defeat")

        captured.on_complete()
        assert.are.equal(1, done_count, "completing the defeat did not release the tail")
        assert.are.equal(9, State.units.v.health, "restore to 4 + recover 5 should leave 9")

        captured.on_complete()
        assert.are.equal(1, done_count, "a re-delivered defeat completion ran the tail twice")
    end)

    it("opens the enemy_defeated window for the sacrifice with a real continuation", function()
        seed()
        local calls, restore = spy_window()
        local done = false
        Combat.apply_damage("v", 9, { source = "spell" }, function()
            done = true
        end)
        answer_with_price_of_devotion()
        restore()

        local got = calls_for(calls, "enemy_defeated")
        assert.are.equal(1, #got, "the sacrifice's defeat never reached the enemy_defeated window")
        assert.are.equal("friend", got[1].context.unit_id)
        assert.are.equal(3, got[1].argc, "the window fired bare (2-arg) — the §52 guard short-circuits it")
        assert.is_function(got[1].on_done)
        assert.is_true(done, "the damage tail never resumed")
        assert.is_nil(State.units.friend, "the sacrifice survived")
        assert.are.equal(9, State.units.v.health)
    end)

    -- S126: AMENDED BY THE JULY 2026 FAQ p32, PRICE OF DEVOTION + DEATH THROES:
    -- "would Price of Devotion also prevent the damage from Death Throes if that
    -- second unit is defeated instead? A: No. Follow-up Question: Does Death
    -- Throes trigger before or after the first unit recovers health? A:
    -- Before." (overrides the S35 Stage A writes-first order ruling). The
    -- lethal 9 is prevented, so v is still at 4; the sacrifice's Death Throes 4
    -- lands FIRST and defeats it -- there is no one left to heal.
    it("S126: Death Throes on the sacrifice splashes the saved ally BEFORE the heal (and can defeat it)", function()
        -- Writes-first / defeat-last: v is restored to 4 and healed to 9, THEN
        -- the sacrifice's defeat processes and its Death Throes 4 splashes v
        -- down to 5. Defeat-first would let the restore rewind past the splash
        -- (9) — or, worse, splash v at its unwritten pre-restore health of 4
        -- and kill it outright.
        seed({ skills = { { name = "Death Throes", level = 4 } } })
        local done = false
        Combat.apply_damage("v", 9, { source = "spell" }, function()
            done = true
        end)
        answer_with_price_of_devotion()

        assert.is_true(done, "the damage tail never resumed")
        assert.is_nil(State.units.friend, "the sacrifice survived")
        assert.is_true(
            State.units.v == nil or State.units.v.health <= 0,
            "Death Throes 4 on v at 4, before any heal: v is defeated"
        )
    end)

    it("an active-unit sacrifice tears down the activation without stranding the turn", function()
        seed()
        State.activation_order = {
            last_player = "player2",
            player1_done = false,
            player2_done = false,
        }
        Actions.begin_activation("friend")

        local calls, restore = spy_window()
        local done = false
        Combat.apply_damage("v", 9, { source = "spell" }, function()
            done = true
        end)
        answer_with_price_of_devotion()
        restore()

        local got = calls_for(calls, "enemy_defeated")
        assert.are.equal(1, #got)
        assert.are.equal(3, got[1].argc, "the defeat ran bare — no continuation channel for the window")
        assert.is_true(done, "the damage tail never resumed — the turn is stranded")
        assert.is_nil(State.units.friend)
        assert.is_nil(State.current_activation, "the dead active unit's activation survived the defeat")
        assert.is_nil(State.pending_decision, "a prompt was left open with nobody to answer it")
        assert.are.equal(9, State.units.v.health)
    end)

    it("the finish latch delivers the resolver's completion exactly once across a drain re-advance", function()
        -- Direct resolver call, bypassing the dispatcher's own once() wrapper:
        -- the resolver must latch its OWN terminal, because it is reached from
        -- inside the defeat drain's pcall, where a swallowed downstream throw
        -- re-advances the drain and would deliver the completion again.
        make_unit({ unit_id = "v", owner = "player1", position = { 0, 1, 0 }, health = 4, max_health = 10 })
        make_unit({ unit_id = "friend", owner = "player1", position = { 2, 1, 0 }, health = 5, max_health = 10 })

        local saved_pd = Combat.process_defeat
        local captured = nil
        Combat.process_defeat = function(_unit_id, _killer_id, on_complete)
            captured = on_complete
        end

        local resolver = SpellsSwift._swift_resolvers["price_of_devotion"]
        local count = 0
        local is_async = resolver(
            Spells.DEFINITIONS["Price of Devotion"],
            { "v", "friend", 4 },
            "player1",
            { target_id = "v", pre_damage_health = 4 },
            function()
                count = count + 1
            end
        )
        Combat.process_defeat = saved_pd

        assert.is_true(is_async, "the resolver did not declare itself async (own resolver_done)")
        assert.are.equal(0, count, "the tail ran before the defeat completed")
        assert.is_function(captured)
        captured()
        captured() -- the drain's re-advance after a swallowed downstream throw
        assert.are.equal(1, count, "a re-delivered completion ran the tail twice")
    end)

    it("survives a nil resolver_done (direct/replay caller), writes intact", function()
        -- `resolver_done` is documented as possibly nil — a spec or a future
        -- replay driver that reaches past resolve_swift_effect. The finish
        -- latch must guard the nil, and the writes must land regardless.
        make_unit({ unit_id = "v", owner = "player1", position = { 0, 1, 0 }, health = 4, max_health = 10 })
        make_unit({ unit_id = "friend", owner = "player1", position = { 2, 1, 0 }, health = 5, max_health = 10 })

        local saved_pd = Combat.process_defeat
        local captured = nil
        Combat.process_defeat = function(_unit_id, _killer_id, on_complete)
            captured = on_complete
        end

        local resolver = SpellsSwift._swift_resolvers["price_of_devotion"]
        local ctx = { target_id = "v", pre_damage_health = 4 }
        local is_async = resolver(Spells.DEFINITIONS["Price of Devotion"], { "v", "friend", 4 }, "player1", ctx, nil)
        Combat.process_defeat = saved_pd

        assert.is_true(is_async, "the resolver did not declare itself async")
        assert.is_function(captured)
        assert.has_no.errors(captured, "a nil resolver_done must not throw from finish")
        assert.is_true(ctx.damage_prevented, "the prevention flag never landed")
        assert.are.equal(9, State.units.v.health, "restore to 4 + recover 5 should leave 9")
    end)
end)
