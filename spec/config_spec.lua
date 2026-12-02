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

describe("Config", function()
    require("config")

    it("exists as a global table", function()
        assert.is_not_nil(Config)
        assert.are.equal("table", type(Config))
    end)

    describe("GUIDS", function()
        it("has GUIDS subtable", function()
            assert.is_not_nil(Config.GUIDS)
            assert.are.equal("table", type(Config.GUIDS))
        end)

        it("battlefield is 0476b1", function()
            assert.are.equal("0476b1", Config.GUIDS.battlefield)
        end)

        it("main_zone is fa3e78", function()
            assert.are.equal("fa3e78", Config.GUIDS.main_zone)
        end)

        it("has zone GUIDs", function()
            assert.are.equal("eeff9e", Config.GUIDS.cleanup_zone)
            assert.are.equal("87675a", Config.GUIDS.red_player_zone)
            assert.are.equal("c475ba", Config.GUIDS.blue_player_zone)
        end)

        it("has hand zone GUIDs", function()
            assert.are.equal("73058e", Config.GUIDS.red_hand_zone)
            assert.are.equal("0c1644", Config.GUIDS.blue_hand_zone)
        end)

        it("has tracker GUIDs", function()
            assert.are.equal("ed55e6", Config.GUIDS.red_tracker_template)
            assert.are.equal("bc4615", Config.GUIDS.blue_tracker_template)
            assert.are.equal("83b26e", Config.GUIDS.red_tracker_active)
            assert.are.equal("e948b2", Config.GUIDS.blue_tracker_active)
        end)

        it("has d20_dice as a table of two GUIDs", function()
            assert.are.equal("table", type(Config.GUIDS.d20_dice))
            assert.are.equal(2, #Config.GUIDS.d20_dice)
        end)
    end)

    describe("PHASES", function()
        it("has 4 gameplay phases", function()
            assert.are.equal(4, #Config.PHASES)
        end)

        it("contains refresh, deploy, action, end_phase in order", function()
            assert.are.equal("refresh", Config.PHASES[1])
            assert.are.equal("deploy", Config.PHASES[2])
            assert.are.equal("action", Config.PHASES[3])
            assert.are.equal("end_phase", Config.PHASES[4])
        end)

        it("ALL_PHASES includes setup and game_over", function()
            local has_setup, has_game_over = false, false
            for _, p in ipairs(Config.ALL_PHASES) do
                if p == "setup" then
                    has_setup = true
                end
                if p == "game_over" then
                    has_game_over = true
                end
            end
            assert.is_true(has_setup)
            assert.is_true(has_game_over)
        end)
    end)

    describe("ECHO_FORMULA", function()
        it("is a function", function()
            assert.are.equal("function", type(Config.ECHO_FORMULA))
        end)

        it("returns 2 for round 1", function()
            assert.are.equal(2, Config.ECHO_FORMULA(1))
        end)

        it("returns 4 for round 2", function()
            assert.are.equal(4, Config.ECHO_FORMULA(2))
        end)

        it("returns 10 for round 5", function()
            assert.are.equal(10, Config.ECHO_FORMULA(5))
        end)

        it("caps at 10 for round 6+", function()
            assert.are.equal(10, Config.ECHO_FORMULA(6))
            assert.are.equal(10, Config.ECHO_FORMULA(10))
        end)
    end)

    describe("constants", function()
        it("has game constants", function()
            assert.are.equal(10, Config.MAX_ECHO_GAIN)
            assert.are.equal(2, Config.STARTING_AP)
            assert.are.equal(7, Config.STARTING_HAND_SIZE)
            assert.are.equal(2, Config.CARDS_DRAWN_PER_REFRESH)
            assert.are.equal(40, Config.MASTERY_TO_WIN)
        end)

        it("has spatial constants", function()
            assert.are.equal(6, Config.DEPLOYMENT_ZONE_RADIUS)
            assert.are.equal(1, Config.REINFORCEMENT_RANGE)
            assert.are.equal(1, Config.ENGAGEMENT_RANGE)
        end)
    end)

    describe("DEPLOYMENT_CORNERS", function()
        it("has 4 corners", function()
            assert.are.equal(4, #Config.DEPLOYMENT_CORNERS)
        end)

        it("each corner has 3 coordinates", function()
            for i, corner in ipairs(Config.DEPLOYMENT_CORNERS) do
                assert.are.equal(3, #corner, "corner " .. i .. " should have 3 values")
            end
        end)
    end)

    describe("CAMERA", function()
        it("has camera defaults", function()
            assert.are.equal(55, Config.CAMERA.pitch)
            assert.are.equal(55, Config.CAMERA.distance)
            assert.are.equal(0, Config.CAMERA.yaw_player1)
            assert.are.equal(180, Config.CAMERA.yaw_player2)
        end)
    end)
end)
