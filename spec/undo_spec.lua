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
require("endgame")
require("phases")
require("actions")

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

describe("Undo", function()
    before_each(function()
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
    end)

    -- =========================================================
    -- push/pop basics
    -- =========================================================

    describe("push/pop basics", function()
        it("push_undo creates a snapshot", function()
            State.players.player1.echo = 10
            State.push_undo()
            assert.is_true(State.undo_available)
            assert.is_not_nil(State.undo_snapshot)
        end)

        it("pop_undo restores state", function()
            State.players.player1.echo = 10
            State.push_undo()
            State.players.player1.echo = 5
            local ok = State.pop_undo()
            assert.is_true(ok)
            assert.are.equal(10, State.players.player1.echo)
            assert.is_false(State.undo_available)
        end)

        it("pop_undo returns false with no snapshot", function()
            local ok = State.pop_undo()
            assert.is_false(ok)
        end)

        it("push_undo overwrites previous snapshot", function()
            State.players.player1.echo = 10
            State.push_undo()
            State.players.player1.echo = 20
            State.push_undo()
            State.players.player1.echo = 30
            State.pop_undo()
            assert.are.equal(20, State.players.player1.echo)
        end)
    end)

    -- =========================================================
    -- Blocked after dice
    -- =========================================================

    describe("blocked after dice", function()
        it("clear_undo clears snapshot", function()
            State.push_undo()
            assert.is_true(State.undo_available)
            State.clear_undo()
            assert.is_false(State.undo_available)
            assert.is_nil(State.undo_snapshot)
        end)

        it("undo_last_action returns false after attack resolves", function()
            local u1 = State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 5 },
            })
            local u2 = State.add_test_unit({
                unit_id = "u2",
                owner = "player2",
                position = { 0.5, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 5 },
            })
            Engagement.update()
            Actions.begin_activation(u1)
            -- S50 (R-S50-1): perform_attack no longer pushes, so arm a move's
            -- undo point first -- otherwise this example passes with no clear
            -- at all. What it pins is perform_attack's roll-time clear_undo
            -- (its "Point of no return" inside the roll callback).
            State.push_undo(u1)
            assert.is_true(State.undo_available, "fixture: a move's undo point is armed")
            Combat._die_override = 5

            local done = false
            Actions.perform_attack(u1, u2, "melee", function()
                done = true
            end)
            assert.is_true(done)
            -- After dice, undo should be cleared
            local result = Actions.undo_last_action()
            assert.is_false(result.valid)
            assert.are.equal("no action to undo", result.reason)
        end)

        it("undo_last_action returns false with no activation", function()
            local result = Actions.undo_last_action()
            assert.is_false(result.valid)
            assert.are.equal("no action to undo", result.reason)
        end)
    end)

    -- =========================================================
    -- Cleared on phase change
    -- =========================================================

    describe("cleared on phase change", function()
        it("cleared on Phases.advance()", function()
            State.current_phase = "deploy"
            State.push_undo()
            assert.is_true(State.undo_available)
            Phases.advance()
            assert.is_false(State.undo_available)
        end)

        it("persists during action phase", function()
            State.push_undo()
            assert.is_true(State.undo_available)
            -- No phase change, undo persists
            assert.is_true(State.undo_available)
        end)
    end)

    -- =========================================================
    -- Cleared on activation end
    -- =========================================================

    describe("cleared on activation end", function()
        it("cleared on end_activation", function()
            local u1 = State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
            })
            Actions.begin_activation(u1)
            State.push_undo()
            assert.is_true(State.undo_available)
            Actions.end_activation()
            assert.is_false(State.undo_available)
        end)

        it("survives within activation", function()
            local u1 = State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
            })
            Actions.begin_activation(u1)
            State.push_undo()
            assert.is_true(State.undo_available)
            -- AP spend doesn't clear undo
            Actions.spend_ap(1)
            assert.is_true(State.undo_available)
        end)
    end)

    -- =========================================================
    -- Full action undo
    -- =========================================================

    describe("full action undo", function()
        it("move + undo restores position and AP", function()
            local u1 = State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 5 },
            })
            Actions.begin_activation(u1)
            local original_ap = State.current_activation.ap
            local original_pos = { 0, 1, 0 }

            -- Manually simulate a move with push_undo. S50 CA-10: the mover is
            -- recorded, as Phases._action_move records it -- a bare push owns
            -- no unit's position, so undo_is_clean() would refuse this move.
            State.push_undo(u1)
            State.units[u1].position = { 2, 1, 0 }
            Actions.spend_ap(1)

            -- Undo
            local result = Actions.undo_last_action()
            assert.is_true(result.valid)
            assert.are.equal(original_pos[1], State.units[u1].position[1])
            assert.are.equal(original_pos[3], State.units[u1].position[3])
            assert.are.equal(original_ap, State.current_activation.ap)
        end)

        it("undo restores engagement state", function()
            local u1 = State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
            })
            State.add_test_unit({
                unit_id = "u2",
                owner = "player2",
                position = { 5, 1, 5 },
            })
            Engagement.update()
            assert.is_false(Engagement.is_engaged(u1))

            Actions.begin_activation(u1)
            -- S50 CA-10: record the mover (see "move + undo restores position and AP").
            State.push_undo(u1)

            -- Move u1 next to u2
            State.units[u1].position = { 5, 1, 5 }
            Engagement.update()
            assert.is_true(Engagement.is_engaged(u1))

            -- Undo restores positions and re-runs engagement
            Actions.undo_last_action()
            assert.is_false(Engagement.is_engaged(u1))
        end)

        it("on_undo event fires", function()
            local fired = false
            Events.on("on_undo", function()
                fired = true
            end, { source_id = "test_undo_event" })

            State.push_undo()
            Actions.undo_last_action()
            assert.is_true(fired)
        end)
    end)

    -- =========================================================
    -- S22 leak fix: _action_after_activation funnel
    -- =========================================================
    -- Every resolution tail that outlives its activation (a retaliation kill,
    -- Fang's bearer-defeated tail, perform_attack's pre-attack
    -- ranged-retaliation cancel, the "end" action, ...) hands the seat off
    -- through Phases._action_after_activation. None of those tails cleared
    -- undo themselves before reaching it, so a player could see an
    -- irreversible outcome (a unit dying to retaliation, an attack the dice
    -- already resolved) and then rewind it. Same exploit class as the
    -- Onslaught undo leak (S12).

    describe("cleared via _action_after_activation funnel (S22 leak fix)", function()
        it("clears undo when handing the seat to the next player", function()
            State.add_test_unit({ unit_id = "u1", owner = "player1" })
            State.add_test_unit({ unit_id = "u2", owner = "player2" })
            State.initiative = "player1"
            -- player1 just went; get_next_activating_player() alternates to
            -- player2 — this is the "hand off mid-round" branch, distinct from
            -- the both-players-done branch that falls through to
            -- Phases.advance() (which already clears undo on its own).
            State.activation_order.last_player = "player1"

            State.push_undo()
            assert.is_true(State.undo_available)

            Phases._action_after_activation("player1")

            assert.is_false(State.undo_available, "undo must not survive the seat handoff")
        end)

        it("clears undo when the last activation of the round advances the phase", function()
            -- Both players out of units: get_next_activating_player() returns
            -- nil and the function falls through to Phases.advance(). Kept as
            -- a companion pin — Phases.advance() already clears undo on its
            -- own (phases.lua:128), so this branch does not by itself prove
            -- the fix, but it documents that the unconditional clear at the
            -- top does not change (or break) this path either.
            State.activation_order.player1_done = true
            State.activation_order.player2_done = true
            State.current_phase = "action"

            State.push_undo()
            assert.is_true(State.undo_available)

            Phases._action_after_activation("player1")

            assert.is_false(State.undo_available)
        end)

        -- Concrete reproduction of one of the leak sites the funnel fix closes:
        -- perform_attack's pre-attack ranged-retaliation cancel. The retaliator
        -- kills the attacker BEFORE perform_attack's own point-of-no-return
        -- clear_undo ever runs, and Phases._action_attack hands off via
        -- _action_after_activation with State.current_activation already nil
        -- (process_defeat tore it down). A move's undo point is armed first
        -- (perform_attack no longer pushes one of its own -- S50, R-S50-1).
        --
        -- ⚠️ Since S50 Combat.resolve_retaliation ALSO clears undo before the
        -- retaliation die, so this example no longer isolates the funnel: it
        -- pins the outcome (no Undo after a retaliation kill). The funnel's own
        -- clear is pinned by "clears undo when handing the seat to the next
        -- player" above, which goes red when the funnel clear is deleted.
        it("clears undo after a ranged attack whose attacker is killed by pre-attack retaliation", function()
            State.add_test_unit({
                unit_id = "atk",
                owner = "player1",
                position = { 0, 1, 0 },
                exhausted = false,
                health = 1,
                max_health = 10,
                stats = { acc = 2, pow = "4/2", rng = 10, spd = 4, def = 12, hp = 10 },
            })
            State.add_test_unit({
                unit_id = "melee_enemy",
                owner = "player2",
                -- S65 (CA-14): touching the shooter (centres 1.0", radii 0.75 +
                -- 0.25) and OFF the firing line -- a legal board. The old spot
                -- (0.5" away, 0.75" bases) overlapped the shooter by 1.0" and
                -- read clear only through the endpoint rule (the verifier);
                -- a touching enemy ON the line would screen the shot
                position = { 0, 1, 1.0 },
                base_radius = 0.25,
                stats = { acc = 5, pow = "6/3", rng = 0, spd = 4, def = 12, hp = 10 },
            })
            State.add_test_unit({
                unit_id = "ranged_target",
                owner = "player2",
                position = { 8, 1, 0 },
                health = 10,
                max_health = 10,
            })
            Engagement.update()

            State.initiative = "player1"
            Actions.begin_activation("atk")
            State.push_undo("atk")
            assert.is_true(State.undo_available, "fixture: a move's undo point is armed")

            -- Retaliation roll: guaranteed kill (crit graze = 1 damage, enough
            -- to kill the 1-HP attacker), same as actions_spec.lua's
            -- "attacker defeated by retaliation cancels attack".
            Combat._die_override = nil
            local orig_roll = Combat.roll_die
            Combat.roll_die = function(_, cb)
                cb(1)
            end

            Phases._action_attack("atk", "ranged_target", "ranged")
            assert.are.equal("retaliation_offer", State.pending_decision and State.pending_decision.type)
            State.resolve_decision({ retaliate = true }) -- S52 CA-26: take the offered hit

            Combat.roll_die = orig_roll

            assert.is_nil(State.units["atk"], "attacker was defeated by retaliation before the die roll")
            assert.is_nil(State.current_activation, "the activation ended with the attacker")
            assert.is_false(State.undo_available, "undo must not survive a retaliation kill that cancelled the attack")
        end)
    end)
end)
