-- S33 — the review round's findings.
--
-- Every one of these is reachable ONLY because Stages A-E converted the
-- emitters: each conversion moved code across a player decision, and a value
-- read on the far side of that decision is a value that can have changed.
--
-- R1  `_begin_activation_commit` indexes `State.units[unit_id]` with no guard,
--     on the far side of the `first_activator_declared` window. The reaction's
--     own resolution chain can remove the declaring unit.
-- R2  `perform_attack` dereferences `attacker.owner` bare on the far side of
--     the `attack_declared` window. The target is guarded; the attacker is not.
-- R3  Stage D captures `cur` and `pre_damage_health` BEFORE the
--     `ally_lethal_damage` window and writes from them AFTER it. Any reaction
--     that heals, damages or removes the target makes both stale --
--     `apply_damage` already re-fetches after its other suspension point.
-- R4  `note_decision_gave_up(_, "clobbered")` fired on every ordinary
--     displacement, including the ~61 deliberate ones, contradicting the
--     field's own contract ("nothing is on screen") and handing a polling bot
--     a false engine-health alarm.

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

describe("S33 review fixes", function()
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
    -- R1 — the declaring unit can be gone when the window closes
    -- =========================================================
    it("R1 survives the declaring unit vanishing during first_activator_declared", function()
        State.initiative = "player1"
        State.activation_order = { last_player = nil, player1_done = false, player2_done = false }
        make_unit({ unit_id = "u1", owner = "player1" })
        table.insert(State.players.player2.hand, "Seize the Initiative")
        State.players.player2.echo = 20

        -- The window is open; the responder's reaction chain removes the unit.
        State._on_pending_decision = function(d)
            if d.type == "swift_reaction" then
                State.units.u1 = nil
            end
        end

        local got = "not delivered"
        local ok, err = pcall(function()
            Actions.begin_activation("u1", function(r)
                got = r
            end)
            State.resolve_decision(nil) -- pass
        end)

        assert.is_true(ok, "begin_activation threw on the far side of the window: " .. tostring(err))
        assert.is_table(got, "the caller was stranded when the unit vanished")
        assert.is_false(got.valid)
        assert.is_nil(State.current_activation, "an activation was built for a unit that no longer exists")
    end)

    -- =========================================================
    -- R2 — the attacker can be gone when attack_declared closes
    -- =========================================================
    it("R2 survives the attacker vanishing during attack_declared", function()
        local uid = make_unit({ unit_id = "a", owner = "player1", position = { 0, 1, 0 } })
        make_unit({ unit_id = "d", owner = "player2", position = { 1, 1, 0 } })
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        Actions.begin_activation(uid)
        -- Shifting Winds, not Rush of Salvation: both answer `attack_declared`.
        -- (Rush left SUPPRESSED_REACTIONS in S34 Stage H; this test keeps the
        -- single-card window shape it was written with.)
        table.insert(State.players.player2.hand, "Shifting Winds")
        State.players.player2.echo = 20
        make_unit({ unit_id = "redirect", owner = "player2", position = { 2, 1, 0 } })

        State._on_pending_decision = function(d)
            if d.type == "swift_reaction" then
                State.units.a = nil
            end
        end

        local result = "not delivered"
        local ok, err = pcall(function()
            Actions.perform_attack("a", "d", "ranged", function(r)
                result = r
            end)
            if State.pending_decision then
                State.resolve_decision(nil)
            end
        end)

        assert.is_true(ok, "perform_attack threw on the far side of the window: " .. tostring(err))
        assert.is_table(result, "the attack callback never ran, so the turn is frozen")
        assert.is_true(result.cancelled == true or result.valid == false, "an attack by a dead unit was resolved")
    end)

    -- ⚠️ THE TEST ABOVE IS KEPT FOR ITS TEARDOWN SHAPE, NOT AS THE R2 GUARD'S
    -- COVER. The S33 mutation round proved it VACUOUS: it drives a RANGED attack
    -- with `State.add_test_unit`'s default `rng = 0`, so `perform_attack` refuses
    -- with "no ranged capability" before `attack_declared` ever fires -- and the
    -- refusal satisfies `result.valid == false` all by itself. Measured with a
    -- probe: `windows = []`. Deleting the guard it names left the whole suite
    -- green.
    --
    -- The real cover, with a ranged attacker that can actually shoot and a
    -- PRECONDITION assertion that the window fired, is in
    -- spec/s33_mutation_fixes_spec.lua under "M1".

    -- =========================================================
    -- R3 — the lethal-damage snapshot must not go stale
    -- =========================================================
    describe("R3 the ally_lethal_damage snapshot", function()
        it("re-reads the target's health after the window rather than writing a snapshot", function()
            make_unit({ unit_id = "v", owner = "player1", health = 4, max_health = 20 })
            local original = SpellsSwift.check_timing_window
            SpellsSwift.check_timing_window = function(window_type, context, on_done)
                if window_type == "ally_lethal_damage" then
                    -- A reaction heals the target while the window is open. The
                    -- blow is no longer lethal and must not be applied from the
                    -- pre-window snapshot.
                    State.units.v.health = 18
                    if on_done then
                        on_done({ responded = true })
                        return
                    end
                    return { responded = true }
                end
                return original(window_type, context, on_done)
            end

            Combat.apply_damage("v", 9, { source = "spell" }, function() end)
            SpellsSwift.check_timing_window = original

            assert.are.equal(
                9,
                State.units.v.health,
                "the write used the stale pre-window health (18 - 9 = 9 expected)"
            )
            assert.is_false(Combat.check_defeat("v"), "a healed unit was defeated by a stale snapshot")
        end)

        it("does not write at all when the reaction removed the target", function()
            make_unit({ unit_id = "v", owner = "player1", health = 4, max_health = 10 })
            local original = SpellsSwift.check_timing_window
            SpellsSwift.check_timing_window = function(window_type, context, on_done)
                if window_type == "ally_lethal_damage" then
                    State.units.v = nil
                    if on_done then
                        on_done({ responded = true })
                        return
                    end
                    return { responded = true }
                end
                return original(window_type, context, on_done)
            end

            local done = false
            local ok, err = pcall(function()
                Combat.apply_damage("v", 9, { source = "spell" }, function()
                    done = true
                end)
            end)
            SpellsSwift.check_timing_window = original

            assert.is_true(ok, "apply_damage threw when the target vanished: " .. tostring(err))
            assert.is_true(done, "the caller was stranded when the target vanished")
        end)
    end)

    -- =========================================================
    -- R4 — the give-up alarm is opt-in, not universal
    -- =========================================================
    describe("R4 note_decision_gave_up on a clobber", function()
        it("stays silent for an ordinary, deliberate clobber", function()
            -- The ~61 plain raisers, several of which clobber on purpose
            -- (_resume_after_move, the Everkeep yield). Before S33 these were
            -- silent; the opt-in must not have changed that.
            State._decision_gave_up = nil
            State._decision_gave_up_reason = nil
            State.set_pending_decision({ type = "A", callback = function() end })
            State.set_pending_decision({ type = "B", callback = function() end })
            assert.is_nil(
                State._decision_gave_up,
                "an intentional clobber raised the engine-health alarm; a polling bot reads that as a fault"
            )
        end)

        it("stays silent when an opted-in entry WAS told", function()
            State._decision_gave_up = nil
            State.set_pending_decision({
                type = "swift_reaction",
                refuse_on_clobber = true,
                on_refused = function() end,
                callback = function() end,
            })
            State.set_pending_decision({ type = "B", callback = function() end })
            assert.is_nil(State._decision_gave_up)
        end)

        it("fires only when an entry asked to be told and could not be", function()
            -- The one genuine anomaly: `refuse_on_clobber` set, but no
            -- `on_refused` to call. That raiser wanted a chain-back and will
            -- never get one, which is exactly what the field means.
            State._decision_gave_up = nil
            State.set_pending_decision({
                type = "swift_reaction",
                refuse_on_clobber = true,
                callback = function() end,
            })
            State.set_pending_decision({ type = "B", callback = function() end })
            assert.are.equal("swift_reaction", State._decision_gave_up)
            assert.are.equal("clobbered", State._decision_gave_up_reason)
        end)

        it("does not fire the alarm AT ALL on an ordinary clobber", function()
            -- ⚠️ THIS TEST USED TO CLAIM SOMETHING IT COULD NOT MEASURE. It was
            -- written as "does not recurse when an on_decision_gave_up handler
            -- raises its own decision" and asserted `fires <= 1` -- but neither
            -- decision it raises carries `refuse_on_clobber`, which is the ONLY
            -- shape that fires the alarm, so the handler fired ZERO times and the
            -- assertion passed trivially. The S33 mutation round caught it, and
            -- also measured that the path it MEANT to test does recurse: 190
            -- re-entries.
            --
            -- Retitled to the property it actually measures, which is a real and
            -- useful one (the ~61 ordinary raisers stay silent). The recursion
            -- bound is covered for real in spec/s33_mutation_fixes_spec.lua,
            -- where the probe raises the shape that fires.
            local fires = 0
            Events.on("on_decision_gave_up", function()
                fires = fires + 1
            end, { source_id = "s33_reentry_probe" })

            local ok = pcall(function()
                State.set_pending_decision({ type = "A", callback = function() end })
                State.set_pending_decision({ type = "B", callback = function() end })
            end)
            Events.off("s33_reentry_probe")

            assert.is_true(ok)
            assert.are.equal(0, fires, "an ordinary clobber raised the engine-health alarm")
        end)
    end)
end)
