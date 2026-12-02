-- S33 Stage F — thread `trigger_context` through the slot walk, and migrate the
-- four defs that can be built with it.
--
-- 🔴 WHY THE THREAD IS NEEDED AND WHY `SpellsSwift.open_reaction()` IS A TRAP.
-- Four of the seven reaction cards that need slots write their filter in terms
-- of the trigger: Shifting Winds ("within 6 inches of the ORIGINAL TARGET"),
-- Arcane Mirroring ("an ally that can perform that same action against the enemy
-- who acted"), Rush of Salvation, Price of Devotion. The obvious source for that
-- is the open-window accessor — and it is wrong, because until S33 Stage A3
-- `_open_reaction` was set AFTER the availability scan, so a filter reading it
-- would see nil during the scan and the real context during the walk. Two sides
-- answering the same question differently is exactly the failure
-- `is_reaction_live` exists to prevent. A3 fixed the ordering; this stage makes
-- the context an explicit PARAMETER anyway, so the walk, the paint and the
-- liveness probe are provably given the same thing rather than sharing a global.
--
-- ⚠️ `candidate_filter` is now called THREE times per candidate per slot (walk
-- scan, prompt paint, liveness probe). Purity is load-bearing, not a convention.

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

describe("S33 Stage F", function()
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
        local uid = State.add_test_unit(opts or {})
        EffectRegistry.register_unit_skills(uid)
        return uid
    end

    -- =========================================================
    -- The thread itself
    -- =========================================================
    describe("the trigger_context thread", function()
        it("reaches a slot's candidate_filter as its fifth argument", function()
            make_unit({ unit_id = "a", owner = "player1" })
            local seen = "never called"
            local def = {
                target_slots = {
                    {
                        kind = "unit",
                        prompt = "pick",
                        filter = "allies",
                        candidate_filter = function(_uid, _answers, _per_slot, _pk, ctx)
                            seen = ctx
                            return true
                        end,
                    },
                },
            }
            State._decision_auto_resolver = function()
                return { target_id = "a" }
            end
            Phases._walk_target_slots("player1", "probe", def, {
                trigger_context = { marker = "S33" },
                on_targets = function() end,
                on_cancel = function() end,
            })
            assert.is_table(seen, "candidate_filter never saw the trigger context")
            assert.are.equal("S33", seen.marker)
        end)

        it("reaches a slot's options function as its third argument", function()
            local seen = "never called"
            local def = {
                target_slots = {
                    {
                        kind = "mode",
                        prompt = "pick",
                        options = function(_answers, _per_slot, ctx)
                            seen = ctx
                            return { "x" }
                        end,
                    },
                },
            }
            State._decision_auto_resolver = function()
                return { card_name = "x" }
            end
            Phases._walk_target_slots("player1", "probe", def, {
                trigger_context = { marker = "S33" },
                on_targets = function() end,
                on_cancel = function() end,
            })
            assert.is_table(seen, "the options function never saw the trigger context")
            assert.are.equal("S33", seen.marker)
        end)

        it("reaches _slot_has_candidates, so the scan asks the walk's question", function()
            make_unit({ unit_id = "a", owner = "player1" })
            local seen = "never called"
            local def = {
                target_slots = {
                    {
                        kind = "unit",
                        prompt = "pick",
                        filter = "allies",
                        candidate_filter = function(_uid, _answers, _per_slot, _pk, ctx)
                            seen = ctx
                            return true
                        end,
                    },
                },
            }
            Phases._slot_has_candidates("player1", def, def.target_slots[1], { marker = "S33" })
            assert.is_table(seen, "the liveness probe never saw the trigger context")
            assert.are.equal("S33", seen.marker)
        end)

        it("is threaded from is_reaction_live, so scan and walk agree", function()
            -- The whole point: a filter that answers "no" for this trigger must
            -- make the card not live, rather than being offered and then refused.
            make_unit({ unit_id = "a", owner = "player1" })
            Spells.DEFINITIONS["S33 Ctx Probe"] = {
                spell_type = "swift",
                echo_cost = 1,
                effect = "curse_of_lethargy",
                timing = { window = "enemy_activation_start" },
                target_slots = {
                    {
                        kind = "unit",
                        prompt = "pick",
                        filter = "allies",
                        candidate_filter = function(_uid, _a, _p, _pk, ctx)
                            return ctx ~= nil and ctx.allow == true
                        end,
                    },
                },
            }
            local live_yes =
                SpellsSwift.is_reaction_live("S33 Ctx Probe", "enemy_activation_start", { allow = true }, "player1")
            local live_no =
                SpellsSwift.is_reaction_live("S33 Ctx Probe", "enemy_activation_start", { allow = false }, "player1")
            Spells.DEFINITIONS["S33 Ctx Probe"] = nil
            assert.is_true(live_yes)
            assert.is_false(live_no, "the scan ignored the trigger context the walk will honour")
        end)

        it("leaves a filter that ignores the context working unchanged", function()
            -- Every existing def takes four arguments. A fifth must not disturb them.
            make_unit({ unit_id = "a", owner = "player1" })
            local calls = 0
            local def = {
                target_slots = {
                    {
                        kind = "unit",
                        prompt = "pick",
                        filter = "allies",
                        candidate_filter = function(uid, _answers, _per_slot, pk)
                            calls = calls + 1
                            return uid == "a" and pk == "player1"
                        end,
                    },
                },
            }
            local got = nil
            State._decision_auto_resolver = function()
                return { target_id = "a" }
            end
            Phases._walk_target_slots("player1", "probe", def, {
                on_targets = function(t)
                    got = t
                end,
                on_cancel = function() end,
            })
            assert.is_table(got)
            assert.are.equal("a", got[1])
            assert.is_true(calls > 0)
        end)
    end)

    -- =========================================================
    -- The four migrated defs
    -- =========================================================
    describe("Endless Rage", function()
        it("offers only EXHAUSTED allies of the responder", function()
            make_unit({ unit_id = "tired", owner = "player2", exhausted = true })
            make_unit({ unit_id = "fresh", owner = "player2", exhausted = false })
            make_unit({ unit_id = "enemy_tired", owner = "player1", exhausted = true })

            local def = Spells.DEFINITIONS["Endless Rage"]
            assert.is_table(def.target_slots, "Endless Rage was never migrated")
            local slot = def.target_slots[1]
            local ok = {}
            for _, uid in ipairs({ "tired", "fresh", "enemy_tired" }) do
                ok[uid] = slot.candidate_filter(uid, {}, {}, "player2", {})
            end
            assert.is_true(ok.tired and true or false)
            assert.is_false(ok.fresh and true or false)
            -- the faction filter, not the predicate, is what excludes the enemy
            assert.are.equal("owned_allies", slot.filter)
        end)

        it("is not live when the responder has no exhausted ally", function()
            make_unit({ unit_id = "fresh", owner = "player2", exhausted = false })
            assert.is_false(SpellsSwift.is_reaction_live("Endless Rage", "action_phase_any", {}, "player2"))
        end)

        it("refreshes the chosen ally when played through its window", function()
            -- S79 F1 (R28-h): Endless Rage's window is the R-28 quiet-point
            -- window now (a proactive swift), not action_phase_any.
            make_unit({ unit_id = "actor", owner = "player1" })
            make_unit({ unit_id = "tired", owner = "player2", exhausted = true })
            State.current_activation = { unit_id = "actor", ap = 2 }
            table.insert(State.players.player2.hand, "Endless Rage")
            State.players.player2.echo = 20
            State._on_pending_decision = function() end

            local raised = SpellsSwift.offer_proactive_window("player1", "actor", {
                on_pass = function() end,
                on_cast = function() end,
            })
            assert.is_true(raised, "Endless Rage was not offered")
            assert.is_table(State.pending_decision, "Endless Rage was not offered")
            State.resolve_decision({ card_name = "Endless Rage" })
            -- the slot picker is now up; answer it with the exhausted ally
            assert.is_table(State.pending_decision, "the unit slot never opened")
            State.resolve_decision({ target_id = "tired" })

            assert.is_false(State.units.tired.exhausted, "the ally was never refreshed")
        end)
    end)

    describe("Brewing Fate", function()
        it("offers exactly the two printed modes", function()
            local def = Spells.DEFINITIONS["Brewing Fate"]
            assert.is_table(def.target_slots, "Brewing Fate was never migrated")
            local slot = def.target_slots[1]
            assert.are.equal("mode", slot.kind)
            local values = {}
            for _, opt in ipairs(slot.options) do
                table.insert(values, type(opt) == "table" and opt.value or opt)
            end
            table.sort(values)
            assert.are.same({ "minus", "plus" }, values)
        end)

        it("applies the chosen modifier to the attack that triggered it", function()
            local uid = make_unit({ unit_id = "a", owner = "player1", position = { 0, 1, 0 } })
            make_unit({
                unit_id = "d",
                owner = "player2",
                position = { 1, 1, 0 },
                health = 20,
                max_health = 20,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 12, hp = 20 },
            })
            State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
            Actions.begin_activation(uid)
            table.insert(State.players.player2.hand, "Brewing Fate")
            State.players.player2.echo = 20
            State._on_pending_decision = function() end
            Combat._die_override = 10

            local result
            Actions.perform_attack("a", "d", "melee", function(r)
                result = r
            end)
            assert.is_table(State.pending_decision, "Brewing Fate was not offered")
            State.resolve_decision({ card_name = "Brewing Fate" })
            assert.is_table(State.pending_decision, "the mode slot never opened")
            State.resolve_decision({ card_name = "minus" })

            assert.is_table(result)
            assert.are.equal(-3, result.acc)
        end)
    end)

    describe("Shifting Winds", function()
        -- S54 R-S54-2: the filter now also asks whether the ATTACKER could shoot
        -- the redirect, so the context must name a real shooter (pre-S54 these
        -- two examples named "atk" with no such unit, which the filter then
        -- never read). The shooter stands at x=-6: 4.5" rim from the victim,
        -- INSIDE the 6" ring, on purpose -- the second example below therefore
        -- pins that the attacker itself is never offered as a redirect
        -- (Combat.validate_attack_geometry's "cannot target itself"); move it
        -- out of the ring and that pin silently disappears.
        local function make_shooter()
            make_unit({ unit_id = "atk", owner = "player1", position = { -6, 1, 0 } })
            State.units.atk.stats.rng = 50
        end

        it("offers only units within 6 inches of the original target, excluding it", function()
            make_shooter()
            make_unit({ unit_id = "victim", owner = "player2", position = { 0, 1, 0 } })
            -- S65 (CA-14): off the attacker's line to the original target -- units screen LoS now
            make_unit({ unit_id = "near", owner = "player2", position = { 3, 1, 3 } })
            make_unit({ unit_id = "far", owner = "player2", position = { 40, 1, 0 } })

            local def = Spells.DEFINITIONS["Shifting Winds"]
            assert.is_table(def.target_slots, "Shifting Winds was never migrated")
            local cf = def.target_slots[1].candidate_filter
            local ctx = { target_id = "victim", attacker_id = "atk", attack_type = "ranged" }
            assert.is_false(cf("victim", {}, {}, "player2", ctx), "the original target must not be offered")
            assert.is_true(cf("near", {}, {}, "player2", ctx))
            assert.is_false(cf("far", {}, {}, "player2", ctx))
        end)

        -- S126: AMENDED BY THE JULY 2026 FAQ p23, SHIFTING WINDS (R-S54-2 overridden):
        -- "Does the new target of the attack have to be within range and LoS from
        -- the attacker? A: No." / "Can I redirect the attack to the attacker? A:
        -- Yes." Only the card's 6 inches of the original target remain. The shooter at
        -- x=-6 is itself inside the ring, so it is moved out for this example.
        it("is not live when nothing is in range to redirect to", function()
            make_shooter()
            State.units.atk.position = { -30, 1, 0 }
            make_unit({ unit_id = "victim", owner = "player2", position = { 0, 1, 0 } })
            make_unit({ unit_id = "far", owner = "player2", position = { 40, 1, 0 } })
            local ctx = { target_id = "victim", attacker_id = "atk", attack_type = "ranged" }
            assert.is_false(SpellsSwift.is_reaction_live("Shifting Winds", "attack_declared", ctx, "player2"))
        end)

        it("redirects the attack when played through its window", function()
            local uid = make_unit({ unit_id = "a", owner = "player1", position = { 0, 1, 0 } })
            State.units.a.stats.rng = 20
            make_unit({ unit_id = "d", owner = "player2", position = { 10, 1, 0 }, health = 20, max_health = 20 })
            -- S65 (CA-14): off the attacker's line to the original target -- units screen LoS now
            make_unit({ unit_id = "r", owner = "player2", position = { 12, 1, 3 }, health = 20, max_health = 20 })
            State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
            Actions.begin_activation(uid)
            table.insert(State.players.player2.hand, "Shifting Winds")
            State.players.player2.echo = 20
            State._on_pending_decision = function() end
            Combat._die_override = 20

            local result
            Actions.perform_attack("a", "d", "ranged", function(r)
                result = r
            end)
            assert.is_table(State.pending_decision, "Shifting Winds was not offered")
            State.resolve_decision({ card_name = "Shifting Winds" })
            assert.is_table(State.pending_decision, "the unit slot never opened")
            State.resolve_decision({ target_id = "r" })

            assert.is_table(result)
            assert.are.equal(20, State.units.d.health, "the original target was hit anyway")
            assert.is_true(State.units.r.health < 20, "the redirect target was not hit")
        end)
    end)

    describe("Arcane Mirroring", function()
        -- S57 / CA-39 (R-S57-1 §2): "can validly attack SOME enemy with that
        -- attack type", no longer "can reach the enemy who acted" -- the caster
        -- picks the target. `other` stands beside a different enemy.
        it("offers only allies that can validly make that kind of attack on some enemy", function()
            make_unit({ unit_id = "actor", owner = "player1", position = { 0, 1, 0 } })
            make_unit({ unit_id = "bystander", owner = "player1", position = { 20, 1, 0 } })
            make_unit({ unit_id = "adjacent", owner = "player2", position = { 1, 1, 0 } })
            make_unit({ unit_id = "other", owner = "player2", position = { 21, 1, 0 } })
            make_unit({ unit_id = "distant", owner = "player2", position = { 40, 1, 0 } })

            local def = Spells.DEFINITIONS["Arcane Mirroring"]
            assert.is_table(def.target_slots, "Arcane Mirroring was never migrated")
            local cf = def.target_slots[1].candidate_filter
            local ctx = { actor_id = "actor", action_type = "attack", attack_type = "melee", ap_cost = 1 }
            assert.is_true(cf("adjacent", {}, {}, "player2", ctx))
            assert.is_true(cf("other", {}, {}, "player2", ctx), "an ally beside a different enemy is a legal mirror")
            assert.is_false(cf("distant", {}, {}, "player2", ctx), "an ally that cannot reach anyone was offered")
        end)

        it("is not live when no ally can mirror the action", function()
            make_unit({ unit_id = "actor", owner = "player1", position = { 0, 1, 0 } })
            make_unit({ unit_id = "distant", owner = "player2", position = { 40, 1, 0 } })
            local ctx = { actor_id = "actor", action_type = "attack", attack_type = "melee", ap_cost = 1 }
            assert.is_false(SpellsSwift.is_reaction_live("Arcane Mirroring", "action_resolved", ctx, "player2"))
        end)
    end)
end)
