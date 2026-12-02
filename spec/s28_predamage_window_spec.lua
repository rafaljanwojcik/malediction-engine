-- S28 Stage A, task A3 — the pre-damage reactive-swift window, and Retribution.
--
-- THE FINDING. `Combat.apply_damage` opened the `damage_about_to_be_dealt`
-- window with a BARE two-argument `SpellsSwift.check_timing_window(...)` call.
-- That function's §52 guard (effects/spells_swift.lua) short-circuits whenever
-- `on_done == nil` and no `State._decision_auto_resolver` test hook is
-- installed:
--
--     if on_done == nil and not State._decision_auto_resolver then
--         deliver({ responded = false })
--         return sync_result
--     end
--
-- Every spec in the suite installs that hook, so the window prompted in tests
-- and NEVER ONCE in a live game. Six printed cards were dead from a seat —
-- Ward of Valcaris, Shield of Andravos, Diehard, Resonant Guard, Retribution
-- and Echo of Sarstan.
--
-- These specs pin the fix and its safety rail:
--   * a 3-arg (bare) caller is untouched — same two-argument window call, same
--     synchronous completion, nothing prompts;
--   * a 4-arg (async) caller offers the window for real, WAITS on it, and only
--     then runs the damage pipeline — which is the ordering the prevention
--     swifts need, since they work by registering an on_damage_about_to_be_dealt
--     handler that the pipeline has to fire AFTER;
--   * the new suspension point carries its own one-shot latch, because it sits
--     BEFORE the pipeline and neither existing latch (`applied`, `tail_ran`)
--     covers a double resume there;
--   * Retribution's reflected damage runs the full damage pipeline, so a
--     Protection carrier gets its prompt, and a reflected kill still processes
--     the defeat before the swift's own tail runs.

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
require("ui")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S28 A3 — the pre-damage swift window", function()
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

    ---Record every call made to SpellsSwift.check_timing_window, including the
    ---ARGUMENT COUNT, and still run the real function. `select("#", ...)` is
    ---the only way to tell "called with two arguments" apart from "called with
    ---a third argument that happens to be nil" — and that distinction IS the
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

    -- =====================================================================
    -- 1. The no-regression net. Written first, must be green before AND after.
    -- =====================================================================

    describe("a bare 3-arg caller", function()
        it("still calls the window with exactly two arguments", function()
            local target = make_unit({ unit_id = "t1", owner = "player1", max_health = 10 })
            local calls, restore = spy_window()

            Combat.apply_damage(target, 4, { source = "attack" })
            restore()

            local pre = calls_for(calls, "damage_about_to_be_dealt")
            assert.are.equal(1, #pre, "the window is still opened exactly once")
            assert.are.equal(2, pre[1].argc, "no third argument — a bare caller has no tail to hand over")
            assert.is_nil(pre[1].on_done)
            assert.are.equal(6, State.units[target].health)
        end)

        it("keeps the §52 short-circuit: a real reactive swift is NOT offered", function()
            -- No _decision_auto_resolver on purpose: this is the LIVE shape.
            local enemy = make_unit({ unit_id = "e1", owner = "player2" })
            activate_unit(enemy)
            local ally = make_unit({ unit_id = "ally", owner = "player1", max_health = 10 })
            give_spell("player1", "Ward of Valcaris", 10)

            Combat.apply_damage(ally, 4, { source = "attack" })

            assert.is_nil(State.pending_decision, "3-arg: nothing prompts, and the call is over when it returns")
            assert.are.equal(6, State.units[ally].health, "damage landed synchronously, undefended")
            assert.are.equal(1, #State.players.player1.hand, "the ward is still in hand — it was never offered")
            assert.are.equal(10, State.players.player1.echo, "and no echo was spent")
        end)

        it("still applies damage synchronously with the whole pipeline", function()
            local target = make_unit({
                unit_id = "resistant",
                owner = "player1",
                max_health = 10,
                skills = { { name = "Resistance", level = 1 } },
            })

            Combat.apply_damage(target, 4, { source = "attack" })

            assert.are.equal(7, State.units[target].health, "Resistance 1 still reduces by 1 on the bare path")
        end)
    end)

    -- =====================================================================
    -- 2. The fix: a 4-arg caller actually opens the window.
    -- =====================================================================

    describe("a 4-arg async caller", function()
        it("hands the window a continuation", function()
            local target = make_unit({ unit_id = "t2", owner = "player1", max_health = 10 })
            local calls, restore = spy_window()

            Combat.apply_damage(target, 4, { source = "attack" }, function() end)
            restore()

            local pre = calls_for(calls, "damage_about_to_be_dealt")
            assert.are.equal(1, #pre, "the window is opened exactly once")
            assert.are.equal(3, pre[1].argc, "THREE arguments — this is the whole finding")
            assert.is_function(pre[1].on_done)
        end)

        it("offers a real reactive swift and SUSPENDS the caller's tail", function()
            local enemy = make_unit({ unit_id = "e1", owner = "player2" })
            activate_unit(enemy)
            local ally = make_unit({ unit_id = "ally", owner = "player1", max_health = 10 })
            give_spell("player1", "Ward of Valcaris", 10)

            local completed = 0
            Combat.apply_damage(ally, 4, { source = "attack" }, function()
                completed = completed + 1
            end)

            assert.is_table(State.pending_decision, "the window prompted — it never has in a live game before now")
            assert.are.equal("swift_reaction", State.pending_decision.type)
            assert.are.equal("player1", State.pending_decision.player_key, "the TARGET's owner responds")
            assert.are.equal(0, completed, "the tail waits — the damage pipeline has not run yet")
            assert.are.equal(10, State.units[ally].health, "and no damage has landed")
        end)

        it("lands the damage once the responder declines", function()
            local enemy = make_unit({ unit_id = "e1", owner = "player2" })
            activate_unit(enemy)
            local ally = make_unit({ unit_id = "ally", owner = "player1", max_health = 10 })
            give_spell("player1", "Ward of Valcaris", 10)

            local completed = 0
            Combat.apply_damage(ally, 4, { source = "attack" }, function()
                completed = completed + 1
            end)
            assert.is_table(State.pending_decision)

            State.resolve_decision(nil) -- declined

            assert.are.equal(1, completed, "exactly once")
            assert.are.equal(6, State.units[ally].health)
            assert.are.equal(1, #State.players.player1.hand, "declining keeps the card")
        end)

        it("lets the ward actually PREVENT the damage — the pipeline runs after the window", function()
            local enemy = make_unit({ unit_id = "e1", owner = "player2" })
            activate_unit(enemy)
            local ally = make_unit({ unit_id = "ally", owner = "player1", max_health = 10 })
            give_spell("player1", "Ward of Valcaris", 10)

            local completed = 0
            Combat.apply_damage(ally, 4, { source = "attack" }, function()
                completed = completed + 1
            end)
            assert.is_table(State.pending_decision)

            State.resolve_decision({ card_name = "Ward of Valcaris", targets = { ally } })

            assert.are.equal(10, State.units[ally].health, "Ward of Valcaris prevents up to 5 — all 4 are gone")
            assert.are.equal(1, completed, "and the caller's tail still ran exactly once")
            assert.are.equal(0, #State.players.player1.hand, "the ward left hand...")
            assert.are.equal(1, #State.players.player1.discard, "...for the discard")
            assert.are.equal(7, State.players.player1.echo, "3 echo spent")
        end)
    end)

    -- =====================================================================
    -- 3. The THIRD one-shot latch.
    -- =====================================================================

    describe("the pre-window latch", function()
        it("runs the pipeline once when the window resumes twice", function()
            local target = make_unit({ unit_id = "t3", owner = "player1", max_health = 10 })

            local original = SpellsSwift.check_timing_window
            SpellsSwift.check_timing_window = function(window_type, context, on_done)
                if window_type == "damage_about_to_be_dealt" and on_done then
                    -- A resolver whose downstream throw was swallowed by
                    -- State.resolve_decision's pcall re-advances its raiser;
                    -- that is what a double resume looks like from here.
                    on_done({ responded = false })
                    on_done({ responded = false })
                    return
                end
                return original(window_type, context, on_done)
            end

            local fired = 0
            Events.on("on_damage_about_to_be_dealt", function()
                fired = fired + 1
            end, { source_id = "spec_a3_pipeline_probe" })

            local completed = 0
            Combat.apply_damage(target, 4, { source = "attack" }, function()
                completed = completed + 1
            end)

            SpellsSwift.check_timing_window = original
            Events.off("spec_a3_pipeline_probe")

            assert.are.equal(1, fired, "the damage pipeline fired ONCE, not twice")
            assert.are.equal(6, State.units[target].health, "4 damage, not 8 — the S19 double-application shape")
            assert.are.equal(1, completed, "and the tail ran once")
        end)
    end)

    -- =====================================================================
    -- 4. Retribution.
    -- =====================================================================

    describe("Retribution", function()
        ---Fire the resolver through the real dispatch point, exactly as
        ---_play_reactive_swift does.
        local function cast_retribution(responder, trigger_context, on_complete)
            local def = Spells.DEFINITIONS["Retribution"]
            SpellsSwift.resolve_swift_effect(def, "Retribution", {}, responder, trigger_context, on_complete)
        end

        it("gives a Protection carrier its prompt on the reflected damage", function()
            local attacker = make_unit({ unit_id = "atk", owner = "player1", max_health = 10, position = { 0, 1, 0 } })
            activate_unit(attacker)
            make_unit({
                unit_id = "guard",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 2 },
                skills = { { name = "Protection", level = 2 } },
            })
            make_unit({ unit_id = "victim", owner = "player2", max_health = 10, position = { 0, 1, 4 } })

            local completed = 0
            cast_retribution("player2", {
                target_id = "victim",
                amount = 4,
                source = "attack",
                source_unit_id = "atk",
            }, function()
                completed = completed + 1
            end)

            assert.is_table(State.pending_decision, "the reflected damage reached the interactive pipeline")
            assert.are.equal("damage_absorb", State.pending_decision.type)
            assert.are.equal("guard", State.pending_decision.context.bearer_id)
            assert.are.equal("atk", State.pending_decision.context.target_id)
            assert.are.equal(0, completed, "and the swift's own tail is waiting on it")

            State.resolve_decision({ absorb = true })

            assert.are.equal(6, State.units.guard.health, "the protector ate all 4")
            assert.are.equal(10, State.units.atk.health, "so the attacker took none")
            assert.are.equal(1, completed)
        end)

        it("still reflects the damage when nobody reacts", function()
            local attacker = make_unit({ unit_id = "atk", owner = "player1", max_health = 10 })
            activate_unit(attacker)
            make_unit({ unit_id = "victim", owner = "player2", max_health = 10 })

            local completed = 0
            cast_retribution("player2", {
                target_id = "victim",
                amount = 3,
                source = "attack",
                source_unit_id = "atk",
            }, function()
                completed = completed + 1
            end)

            assert.are.equal(7, State.units.atk.health)
            assert.are.equal(1, completed)
        end)

        it("processes the defeat when the reflection kills, before running its tail", function()
            local attacker = make_unit({ unit_id = "atk", owner = "player1", max_health = 4 })
            activate_unit(attacker)
            make_unit({ unit_id = "victim", owner = "player2", max_health = 10 })

            local alive_at_tail = true
            local completed = 0
            cast_retribution("player2", {
                target_id = "victim",
                amount = 9,
                source = "attack",
                source_unit_id = "atk",
            }, function()
                alive_at_tail = State.units.atk ~= nil
                completed = completed + 1
            end)

            assert.is_nil(State.units.atk, "the attacker is gone")
            assert.is_false(alive_at_tail, "the defeat had already been processed when the tail ran")
            assert.are.equal(1, completed)
        end)

        it("runs its tail exactly once", function()
            local attacker = make_unit({ unit_id = "atk", owner = "player1", max_health = 10 })
            activate_unit(attacker)
            make_unit({ unit_id = "victim", owner = "player2", max_health = 10 })

            local completed = 0
            cast_retribution("player2", {
                target_id = "victim",
                amount = 2,
                source = "attack",
                source_unit_id = "atk",
            }, function()
                completed = completed + 1
            end)

            assert.are.equal(1, completed)
        end)

        it("completes without reflecting when the attacker is already gone", function()
            local completed = 0
            cast_retribution("player2", {
                target_id = "victim",
                amount = 4,
                source = "attack",
                source_unit_id = "ghost",
            }, function()
                completed = completed + 1
            end)

            assert.are.equal(1, completed, "a no-op resolver must still let the dispatcher finish")
        end)

        it("does NOT re-open the damage window — the reflection is tagged as a spell", function()
            local attacker = make_unit({ unit_id = "atk", owner = "player1", max_health = 10 })
            activate_unit(attacker)
            make_unit({ unit_id = "victim", owner = "player2", max_health = 10 })
            -- The attacker's owner holds a Retribution of their own. If the
            -- reflection were tagged source = "attack" the timing filter would
            -- pass and the two cards would bounce the hit back and forth.
            give_spell("player1", "Retribution", 10)

            cast_retribution("player2", {
                target_id = "victim",
                amount = 3,
                source = "attack",
                source_unit_id = "atk",
            }, function() end)

            assert.is_nil(State.pending_decision, "no counter-Retribution was offered")
            assert.are.equal(7, State.units.atk.health)
        end)
    end)

    -- =====================================================================
    -- 5. S28 Wave 1 -- the payload a REAL seat click sends.
    --
    -- ui.lua's `_on_swift_reaction_slot_click` ends in
    -- `UI_Decision.resolve({ card_name = card_name })` and NOTHING else, so
    -- `choice.targets` is nil on every click a player is able to make.
    -- Section 2's "lets the ward actually PREVENT the damage" test hands the
    -- engine `{ card_name = ..., targets = { ally } }` -- a payload no HUD
    -- button can produce -- so it only ever proved the SCRIPTED path. Driven
    -- through the real global, all four allies-filtered wards charged their
    -- echo, discarded themselves and prevented nothing.
    --
    -- Every test below therefore fires `onSwiftReactionBtn1Click()`, the exact
    -- global the panel's first slot is bound to in the save's XmlUI.
    -- =====================================================================

    describe("driven through the real swift-reaction button", function()
        before_each(function()
            State._on_pending_decision = function(d)
                UI_Decision.show(d)
            end
        end)

        after_each(function()
            State._on_pending_decision = nil
        end)

        ---An enemy mid-activation, an ally holding exactly one reactive swift,
        ---and inbound damage driven through the ASYNC (4-arg) `apply_damage`
        ---that `Actions.perform_attack` uses. Returns the ally id, the enemy id
        ---and a reader for the caller-tail count.
        ---@param card string Swift card seeded into player1's hand
        ---@param opts? table {amount?, max_health?, skills?, discard?}
        local function inbound(card, opts)
            opts = opts or {}
            local enemy = make_unit({ unit_id = "e1", owner = "player2", max_health = 20 })
            activate_unit(enemy)
            local ally = make_unit({
                unit_id = "ally",
                owner = "player1",
                max_health = opts.max_health or 20,
                skills = opts.skills,
            })
            for _, c in ipairs(opts.discard or {}) do
                table.insert(State.players.player1.discard, c)
            end
            give_spell("player1", card, 10)
            local completed = 0
            Combat.apply_damage(ally, opts.amount or 5, {
                source = "attack",
                source_unit_id = enemy,
            }, function()
                completed = completed + 1
            end)
            return ally, enemy, function()
                return completed
            end
        end

        it("Ward of Valcaris prevents the damage off a bare card click", function()
            local ally, _, completions = inbound("Ward of Valcaris", { amount = 5 })
            assert.is_table(State.pending_decision, "the window must be up before the click")

            onSwiftReactionBtn1Click()

            assert.are.equal(20, State.units[ally].health, "prevention 5 absorbs all 5 -- 15 means it did nothing")
            assert.are.equal(7, State.players.player1.echo, "3 echo spent")
            assert.are.equal(0, #State.players.player1.hand)
            assert.are.equal(1, #State.players.player1.discard)
            assert.are.equal(1, completions(), "and the damage caller's tail ran exactly once")
        end)

        it("Shield of Andravos prevents the damage off a bare card click", function()
            local ally = inbound("Shield of Andravos", { amount = 8 })
            onSwiftReactionBtn1Click()

            assert.are.equal(20, State.units[ally].health, "prevention 10 absorbs all 8")
            assert.are.equal(6, State.players.player1.echo, "4 echo spent")
        end)

        it("Diehard floors the ally at 1 health off a bare card click", function()
            local ally = inbound("Diehard", { amount = 25 })
            onSwiftReactionBtn1Click()

            assert.are.equal(1, State.units[ally].health, "the floor held -- 0 means the card did nothing")
            assert.are.equal(7, State.players.player1.echo)
        end)

        it("Resonant Guard absorbs and pays out off a bare card click", function()
            local ally = inbound("Resonant Guard", {
                amount = 5,
                discard = { "Ward of Valcaris", "Diehard" },
            })
            onSwiftReactionBtn1Click()

            assert.are.equal(17, State.units[ally].health, "2 spells in discard = 2 damage absorbed")
            assert.are.equal(9, State.players.player1.echo, "10 - 3 cost + 2 gained; 7 means no gain fired")
        end)

        it("Retribution still reflects off a bare card click", function()
            local ally, enemy = inbound("Retribution", { amount = 5 })
            onSwiftReactionBtn1Click()

            assert.are.equal(15, State.units[enemy].health, "the attacker took it back")
            assert.are.equal(15, State.units[ally].health, "Retribution does not prevent -- the ally still took 5")
            assert.are.equal(7, State.players.player1.echo)
        end)

        -- -----------------------------------------------------------------
        -- Scope. The default is for THIS window, and only when nobody chose.
        -- -----------------------------------------------------------------

        ---Capture the `targets` array each swift is dispatched with.
        local function spy_dispatch()
            local seen = {}
            local original = SpellsSwift.resolve_swift_effect
            SpellsSwift.resolve_swift_effect = function(def, card_name, targets, ...)
                table.insert(seen, { card_name = card_name, targets = targets })
                return original(def, card_name, targets, ...)
            end
            return seen, function()
                SpellsSwift.resolve_swift_effect = original
            end
        end

        it("does NOT default a target in a different window", function()
            local enemy = make_unit({ unit_id = "e1", owner = "player2", max_health = 20 })
            activate_unit(enemy)
            local ally = make_unit({ unit_id = "ally", owner = "player1", max_health = 20 })
            -- Disembody is `hit_scored`, allies-filtered, and its resolver reads
            -- targets[1] exactly like the wards do. It is NOT this window, so
            -- the default must not reach it: the repair for hit_scored is a
            -- different (still open) decision.
            give_spell("player1", "Disembody", 10)

            local seen, restore = spy_dispatch()
            SpellsSwift.check_timing_window("hit_scored", { target_id = ally }, function() end)
            assert.is_table(State.pending_decision)
            onSwiftReactionBtn1Click()
            restore()

            assert.are.equal(1, #seen, "the swift was dispatched")
            assert.are.equal("Disembody", seen[1].card_name)
            assert.are.equal(0, #seen[1].targets, "hit_scored gets NO default target")
        end)

        it("does NOT default a target for a card that declares none", function()
            -- Retribution and Echo of Sarstan share this window with the four
            -- wards but declare no target_filter at all: they read
            -- `trigger_context`, never a target. Handing Retribution the
            -- damaged ally would push that ally through _gate_swift_immunity,
            -- so a Spell-Immune ALLY could void a reflection aimed at the
            -- ENEMY -- and would be asked to, mid-attack, for no reason.
            local ally, enemy = inbound("Retribution", {
                amount = 5,
                skills = { { name = "Spell Immunity", level = 1 } },
            })

            local seen, restore = spy_dispatch()
            onSwiftReactionBtn1Click()
            restore()

            assert.is_nil(State.pending_decision, "the immune ally is never asked about a spell aimed elsewhere")
            assert.are.equal(1, #seen, "Retribution was dispatched, not voided by the ally's immunity")
            assert.are.equal(0, #seen[1].targets, "Retribution takes no target")
            assert.are.equal(15, State.units[enemy].health, "and the reflection still lands")
            assert.are.equal(15, State.units[ally].health)
        end)

        it("does NOT override targets a scripted caller supplied", function()
            local ally = inbound("Ward of Valcaris", { amount = 5 })
            local other = make_unit({ unit_id = "ally2", owner = "player1", max_health = 20 })

            local seen, restore = spy_dispatch()
            State.resolve_decision({ card_name = "Ward of Valcaris", targets = { other } })
            restore()

            assert.are.equal(1, #seen)
            assert.are.equal(other, seen[1].targets[1], "the scripted target must win")
            assert.are.equal(15, State.units[ally].health, "so the DAMAGED ally is not warded")

            -- ...and the ward really did land on the other ally.
            Combat.apply_damage(other, 4, { source = "spell" })
            assert.are.equal(20, State.units[other].health)
        end)

        it("defaults to the damaged unit, not to any other ally", function()
            make_unit({ unit_id = "bystander", owner = "player1", max_health = 20 })
            local ally = inbound("Ward of Valcaris", { amount = 5 })

            local seen, restore = spy_dispatch()
            onSwiftReactionBtn1Click()
            restore()

            assert.are.equal(1, #seen[1].targets, "exactly one default target")
            assert.are.equal(ally, seen[1].targets[1], "and it is context.target_id")
        end)

        -- -----------------------------------------------------------------
        -- The behaviour change the default brings with it, pinned on purpose.
        -- -----------------------------------------------------------------

        it("lets a Spell-Immune ally void its own ward, with the echo already gone", function()
            local ally, _, completions = inbound("Ward of Valcaris", {
                amount = 5,
                skills = { { name = "Spell Immunity", level = 1 } },
            })
            assert.are.equal("swift_reaction", State.pending_decision.type)

            onSwiftReactionBtn1Click()

            -- _gate_swift_immunity now has a real unit to walk, so the ally's
            -- own owner is asked whether to ignore the spell (game_rules.md:530
            -- -- Spell Immunity ignores the ENTIRE effect, friendly or not).
            assert.is_table(State.pending_decision, "the immunity prompt must be raised")
            assert.are.equal("spell_immunity", State.pending_decision.type)
            assert.are.equal("player1", State.pending_decision.player_key)

            State.resolve_decision({ ignore = true })

            assert.are.equal(15, State.units[ally].health, "the ward was voided, so the damage landed")
            assert.are.equal(7, State.players.player1.echo, "the echo was deducted ABOVE the gate -- it is gone")
            assert.are.equal(1, #State.players.player1.discard, "and so is the card")
            assert.are.equal(1, completions())
        end)

        it("still wards when a Spell-Immune ally declines to ignore it", function()
            local ally = inbound("Ward of Valcaris", {
                amount = 5,
                skills = { { name = "Spell Immunity", level = 1 } },
            })
            onSwiftReactionBtn1Click()
            State.resolve_decision({ ignore = false })

            assert.are.equal(20, State.units[ally].health)
        end)
    end)

    -- =====================================================================
    -- 6. S28 Wave 1 -- the prompt line the defender actually reads.
    -- =====================================================================

    describe("the swift_reaction HUD prompt", function()
        local ui_calls

        before_each(function()
            ui_calls = {}
            _G.UI.setAttribute = function(id, attr, val)
                table.insert(ui_calls, { id = id, attr = attr, val = val })
            end
        end)

        local function last_prompt_text()
            local found = nil
            for _, c in ipairs(ui_calls) do
                if c.id == "enginePromptText" and c.attr == "text" then
                    found = c.val
                end
            end
            return found
        end

        it("names the victim, the amount and the attacker", function()
            local enemy = make_unit({
                unit_id = "e1",
                owner = "player2",
                card_name = "Rageborn Brute",
                max_health = 20,
            })
            activate_unit(enemy)
            local ally = make_unit({
                unit_id = "ally",
                owner = "player1",
                card_name = "Shieldbearer",
                max_health = 20,
            })
            give_spell("player1", "Ward of Valcaris", 10)

            Combat.apply_damage(ally, 5, { source = "attack", source_unit_id = enemy }, function() end)
            UI_Decision.show(State.pending_decision)

            local text = last_prompt_text()
            assert.is_string(text)
            assert.are.equal(
                "SWIFT REACTION — 5 damage to Shieldbearer from Rageborn Brute (1 available)",
                text,
                "the exact headline the defender reads before committing 3 echo and a card"
            )
            assert.truthy(text:find("Shieldbearer", 1, true), "the unit about to be hit must be named: " .. text)
            assert.truthy(text:find("5", 1, true), "the amount must be shown: " .. text)
            assert.truthy(text:find("Rageborn Brute", 1, true), "the attacker must be named: " .. text)
            assert.falsy(
                text:find("damage_about_to_be_dealt", 1, true),
                "the raw internal window id must not reach the seat: " .. text
            )
        end)

        -- =============================================================
        -- The DOCUMENTED graceful degradation. `_damage_window_label`'s own
        -- doc comment promises it "degrades one clause at a time rather than
        -- all at once: a missing attacker (splash, a spell, an environmental
        -- source) drops the 'from ...' tail and keeps the victim and the
        -- amount." Neither half had a test — the S28 Wave 1 verifier removed
        -- the attacker guard (headline renders "... from nil") and the amount
        -- fallback (renders "nil damage to ...") and the suite stayed GREEN
        -- both times. Both are player-visible in exactly the non-attack damage
        -- sources the comment names.
        -- =============================================================

        it("drops the 'from' tail when there is no attacker, and never prints nil", function()
            UI_Decision.show({
                type = "swift_reaction",
                player_key = "player1",
                context = {
                    window_type = "damage_about_to_be_dealt",
                    -- terrain / splash / environmental: no source_unit_id
                    trigger_context = { target_id = "ally", amount = 3, source = "terrain" },
                    available_swifts = { "Ward of Valcaris" },
                },
            })

            local text = last_prompt_text()
            assert.is_string(text)
            assert.falsy(text:find("nil", 1, true), "a missing attacker must not render as 'nil': " .. text)
            assert.falsy(text:find(" from ", 1, true), "the 'from' tail must be dropped entirely: " .. text)
            assert.truthy(text:find("3 damage", 1, true), "the amount must survive: " .. text)
        end)

        it("falls back for a missing amount instead of printing nil", function()
            UI_Decision.show({
                type = "swift_reaction",
                player_key = "player1",
                context = {
                    window_type = "damage_about_to_be_dealt",
                    trigger_context = { target_id = "ally", source = "attack" },
                    available_swifts = { "Ward of Valcaris" },
                },
            })

            local text = last_prompt_text()
            assert.is_string(text)
            assert.falsy(text:find("nil", 1, true), "a missing amount must not render as 'nil': " .. text)
            assert.truthy(text:find("?", 1, true), "the documented '?' fallback must be used: " .. text)
        end)

        it("still names the caster and the card on the spell_play window", function()
            UI_Decision.show({
                type = "swift_reaction",
                player_key = "player2",
                context = {
                    window_type = "spell_play",
                    trigger_context = { player_key = "player1", card_name = "Twin Flames" },
                    available_swifts = { "Neutralizing Ward" },
                },
            })

            local text = last_prompt_text()
            assert.truthy(text:find("P1 casting Twin Flames", 1, true), text)
        end)
    end)
end)
