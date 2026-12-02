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

describe("Performance", function()
    it("10v10 three-round simulation completes under 5 seconds", function()
        math.randomseed(42)
        Combat._die_override = 4

        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()

        -- Set up 10 units per player
        for i = 1, 10 do
            State.add_test_unit({
                unit_id = "p1_u" .. i,
                owner = "player1",
                position = { i * 2, 1, 0 },
                health = 5,
                max_health = 5,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 5 },
                skills = { { name = "Tough", level = 1 } },
            })
            State.add_test_unit({
                unit_id = "p2_u" .. i,
                owner = "player2",
                position = { i * 2, 1, 4 },
                health = 5,
                max_health = 5,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 5 },
                skills = { { name = "Tough", level = 1 } },
            })
        end

        -- Give players cards and echo
        for _, pk in ipairs({ "player1", "player2" }) do
            State.players[pk].echo = 20
            State.players[pk].deck = { "C1", "C2", "C3", "C4", "C5", "C6", "C7", "C8", "C9", "C10" }
            State.players[pk].hand = { "H1", "H2", "H3" }
        end

        Engagement.update()

        local start = os.clock()

        -- Simulate 3 rounds
        for _ = 1, 3 do
            -- Refresh phase (skip first round since we start in action)
            if State.current_phase ~= "action" then
                -- Advance through deploy to action
                if State.current_phase == "refresh" then
                    Phases.advance() -- deploy
                end
                Phases.advance() -- action
            end

            -- Action phase: 2 activations per player
            local activations_done = 0
            while activations_done < 4 do
                local next_player = Actions.get_next_activating_player()
                if not next_player then
                    break
                end

                -- Find a refreshed unit for this player
                local unit_to_activate
                for uid, unit in pairs(State.units) do
                    if unit.owner == next_player and not unit.exhausted then
                        unit_to_activate = uid
                        break
                    end
                end

                if not unit_to_activate then
                    break
                end

                Actions.begin_activation(unit_to_activate)

                -- Find an enemy to attack (if adjacent)
                local attacker = State.units[unit_to_activate]
                if attacker then
                    for tid, target in pairs(State.units) do
                        if target.owner ~= attacker.owner and target.health > 0 then
                            local dist = Movement.distance(attacker.position, target.position)
                            if dist <= 1 then
                                Actions.perform_attack(unit_to_activate, tid, "melee", function() end)
                                break
                            end
                        end
                    end
                end

                Actions.end_activation()
                activations_done = activations_done + 1
            end

            -- End phase
            Phases.advance() -- end_phase
            if State.current_phase == "game_over" then
                break
            end
            -- Next round: advance to refresh
            Phases.advance() -- refresh (new round)
        end

        local elapsed = os.clock() - start
        assert.is_true(elapsed < 5, "Simulation took " .. elapsed .. "s (limit: 5s)")
    end)
end)
