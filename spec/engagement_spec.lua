require("spec.tts_mock")
require("lua.config")
require("lua.state")
require("lua.events")
require("effects.registry")
require("lua.movement")
require("lua.geometry")
require("lua.terrain")
require("lua.engagement")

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

describe("Engagement", function()
    before_each(function()
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
    end)

    -- =========================================================
    -- Engagement detection
    -- =========================================================

    describe("update", function()
        it("detects engagement between nearby enemies", function()
            State.add_test_unit({ unit_id = "p1_u", owner = "player1", position = { 0, 1, 0 } })
            State.add_test_unit({ unit_id = "p2_u", owner = "player2", position = { 0.5, 1, 0 } })
            Engagement.update()
            assert.is_true(Engagement.is_engaged("p1_u"))
            assert.is_true(Engagement.is_engaged("p2_u"))
        end)

        it("does not detect engagement between distant enemies", function()
            State.add_test_unit({ unit_id = "p1_u", owner = "player1", position = { 0, 1, 0 } })
            State.add_test_unit({ unit_id = "p2_u", owner = "player2", position = { 5, 1, 0 } })
            Engagement.update()
            assert.is_false(Engagement.is_engaged("p1_u"))
            assert.is_false(Engagement.is_engaged("p2_u"))
        end)

        it("does not engage allied units", function()
            State.add_test_unit({ unit_id = "u1", owner = "player1", position = { 0, 1, 0 } })
            State.add_test_unit({ unit_id = "u2", owner = "player1", position = { 0.5, 1, 0 } })
            Engagement.update()
            assert.is_false(Engagement.is_engaged("u1"))
            assert.is_false(Engagement.is_engaged("u2"))
        end)

        it("handles multiple engaged pairs", function()
            State.add_test_unit({ unit_id = "a1", owner = "player1", position = { 0, 1, 0 } })
            State.add_test_unit({ unit_id = "b1", owner = "player2", position = { 0.5, 1, 0 } })
            State.add_test_unit({ unit_id = "a2", owner = "player1", position = { 10, 1, 0 } })
            State.add_test_unit({ unit_id = "b2", owner = "player2", position = { 10.5, 1, 0 } })
            Engagement.update()
            assert.is_true(Engagement.is_engaged_with("a1", "b1"))
            assert.is_true(Engagement.is_engaged_with("a2", "b2"))
            assert.is_false(Engagement.is_engaged_with("a1", "b2"))
        end)

        -- S64 (CA-23, G32): this example used to assert the OPPOSITE -- "does
        -- not engage when LoE blocked by tall obstacle". game_rules §14.6 and
        -- the §20 glossary make engagement distance-only ("Engaged: Within 1"
        -- of an enemy. (Melee attacks additionally require LoE to the
        -- target.)"); LoE bites at the free hit, not at the pair.
        it("engages across a tall obstacle -- LoE is a melee-attack requirement, not an engagement one", function()
            -- S65 (CA-14): a tall REGION between the two centres, not a
            -- Physics.cast stub (the ray layer is gone). Headless, engagement
            -- measures centre distance, so the pair sits 0.5" apart.
            local poly = { { 0.2, -0.2 }, { 0.3, -0.2 }, { 0.3, 0.2 }, { 0.2, 0.2 } }
            Terrain.register_terrain({
                guid = "post",
                card_name = "Post",
                position = { 0.25, 0, 0 },
                footprint = Geometry.make_footprint({ poly }, { 0.25, 0 }, 0),
                regions = { { kind = "tall", polygon = poly } },
                skills = {},
            })
            State.add_test_unit({ unit_id = "p1_u", owner = "player1", position = { 0, 1, 0 } })
            State.add_test_unit({ unit_id = "p2_u", owner = "player2", position = { 0.5, 1, 0 } })
            assert.is_false(Movement.has_loe({ 0, 1, 0 }, { 0.5, 1, 0 }).clear, "fixture: the post blocks the line")
            Engagement.update()
            assert.is_true(Engagement.is_engaged("p1_u"))
            assert.is_true(Engagement.is_engaged_with("p1_u", "p2_u"))
            Terrain.reset()
        end)

        it("fires on_engagement_changed event when pairs change", function()
            local fired = false
            local event_data = nil
            Events.on("on_engagement_changed", function(data)
                fired = true
                event_data = data
            end)

            State.add_test_unit({ unit_id = "p1_u", owner = "player1", position = { 0, 1, 0 } })
            State.add_test_unit({ unit_id = "p2_u", owner = "player2", position = { 0.5, 1, 0 } })
            Engagement.update()
            assert.is_true(fired)
            assert.are.equal(1, #event_data.added)
            assert.are.equal(0, #event_data.removed)
        end)

        it("fires event with removed pairs when disengaging", function()
            State.add_test_unit({ unit_id = "p1_u", owner = "player1", position = { 0, 1, 0 } })
            State.add_test_unit({ unit_id = "p2_u", owner = "player2", position = { 0.5, 1, 0 } })
            Engagement.update()

            local removed_data = nil
            Events.on("on_engagement_changed", function(data)
                removed_data = data
            end, { source_id = "disengage_test" })

            -- Move p2_u far away
            State.units["p2_u"].position = { 20, 1, 0 }
            Engagement.update()
            assert.is_not_nil(removed_data)
            assert.are.equal(0, #removed_data.added)
            assert.are.equal(1, #removed_data.removed)
        end)

        it("does not fire event when nothing changed", function()
            State.add_test_unit({ unit_id = "p1_u", owner = "player1", position = { 0, 1, 0 } })
            State.add_test_unit({ unit_id = "p2_u", owner = "player2", position = { 0.5, 1, 0 } })
            Engagement.update()

            local fired_again = false
            Events.on("on_engagement_changed", function()
                fired_again = true
            end, { source_id = "no_change_test" })

            -- Update again with no position changes
            Engagement.update()
            assert.is_false(fired_again)
        end)
    end)

    -- =========================================================
    -- Queries
    -- =========================================================

    describe("is_engaged", function()
        it("returns false for unengaged unit", function()
            State.add_test_unit({ unit_id = "lone", owner = "player1", position = { 0, 1, 0 } })
            Engagement.update()
            assert.is_false(Engagement.is_engaged("lone"))
        end)

        it("returns false for nonexistent unit", function()
            assert.is_false(Engagement.is_engaged("ghost"))
        end)
    end)

    describe("is_engaged_with", function()
        it("returns true for engaged pair", function()
            State.add_test_unit({ unit_id = "a", owner = "player1", position = { 0, 1, 0 } })
            State.add_test_unit({ unit_id = "b", owner = "player2", position = { 0.5, 1, 0 } })
            Engagement.update()
            assert.is_true(Engagement.is_engaged_with("a", "b"))
            assert.is_true(Engagement.is_engaged_with("b", "a"))
        end)

        it("returns false for non-engaged pair", function()
            State.add_test_unit({ unit_id = "a", owner = "player1", position = { 0, 1, 0 } })
            State.add_test_unit({ unit_id = "b", owner = "player2", position = { 10, 1, 0 } })
            Engagement.update()
            assert.is_false(Engagement.is_engaged_with("a", "b"))
        end)
    end)

    describe("get_engaged_enemies", function()
        it("returns engaged enemies sorted", function()
            State.add_test_unit({ unit_id = "hero", owner = "player1", position = { 0, 1, 0 } })
            State.add_test_unit({ unit_id = "enemy_a", owner = "player2", position = { 0.3, 1, 0 } })
            State.add_test_unit({ unit_id = "enemy_b", owner = "player2", position = { 0, 1, 0.4 } })
            Engagement.update()
            local enemies = Engagement.get_engaged_enemies("hero")
            assert.are.equal(2, #enemies)
            assert.are.equal("enemy_a", enemies[1])
            assert.are.equal("enemy_b", enemies[2])
        end)

        it("returns empty for unengaged unit", function()
            State.add_test_unit({ unit_id = "solo", owner = "player1", position = { 0, 1, 0 } })
            Engagement.update()
            local enemies = Engagement.get_engaged_enemies("solo")
            assert.are.equal(0, #enemies)
        end)
    end)

    -- =========================================================
    -- Retaliation identification
    -- =========================================================

    describe("get_retaliators", function()
        before_each(function()
            State.add_test_unit({ unit_id = "actor", owner = "player1", position = { 0, 1, 0 } })
            State.add_test_unit({ unit_id = "foe1", owner = "player2", position = { 0.5, 1, 0 } })
            State.add_test_unit({ unit_id = "foe2", owner = "player2", position = { 0, 1, 0.5 } })
            Engagement.update()
        end)

        it("returns retaliators for move action", function()
            local ret = Engagement.get_retaliators("actor", "move")
            assert.are.equal(2, #ret)
        end)

        it("returns retaliators for charge action", function()
            local ret = Engagement.get_retaliators("actor", "charge")
            assert.are.equal(2, #ret)
        end)

        it("returns retaliators for ranged_attack", function()
            local ret = Engagement.get_retaliators("actor", "ranged_attack")
            assert.are.equal(2, #ret)
        end)

        it("returns empty for shift action", function()
            local ret = Engagement.get_retaliators("actor", "shift")
            assert.are.equal(0, #ret)
        end)

        it("returns empty for forced_movement", function()
            local ret = Engagement.get_retaliators("actor", "forced_movement")
            assert.are.equal(0, #ret)
        end)
    end)

    describe("check_retaliation", function()
        it("returns has_retaliators=true when retaliators exist", function()
            State.add_test_unit({ unit_id = "actor", owner = "player1", position = { 0, 1, 0 } })
            State.add_test_unit({ unit_id = "foe", owner = "player2", position = { 0.5, 1, 0 } })
            Engagement.update()
            local result = Engagement.check_retaliation("actor", "move")
            assert.is_true(result.has_retaliators)
            assert.are.equal(1, #result.retaliators)
        end)

        it("returns has_retaliators=false when no retaliators", function()
            State.add_test_unit({ unit_id = "actor", owner = "player1", position = { 0, 1, 0 } })
            Engagement.update()
            local result = Engagement.check_retaliation("actor", "move")
            assert.is_false(result.has_retaliators)
        end)
    end)

    -- =========================================================
    -- Reset
    -- =========================================================

    describe("reset", function()
        it("clears all engagement state", function()
            State.add_test_unit({ unit_id = "a", owner = "player1", position = { 0, 1, 0 } })
            State.add_test_unit({ unit_id = "b", owner = "player2", position = { 0.5, 1, 0 } })
            Engagement.update()
            assert.is_true(Engagement.is_engaged("a"))

            Engagement.reset()
            assert.is_false(Engagement.is_engaged("a"))
        end)
    end)
end)
