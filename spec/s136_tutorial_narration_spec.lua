-- S136 (owner, 2026-11-15, phase_3l.md section 3 item 8): "The game does not
-- wait for narration to end talking, it skips to next if engine finishes the
-- step. It should only skip if player executed described action before
-- narration ended."
--
-- A lesson's clip is held to its end. While it plays:
--   * a lesson about the PLAYER's own step is cut only by the player answering
--     that step (the lesson changes because they acted);
--   * a lesson about something the player only watches (welcome, the bot's
--     turn, the bot placing) is never cut, and the bot waits for it.
require("spec.tts_mock")
require("lua.config")
require("lua.state")
require("lua.events")
require("lua.flow")
require("lua.ui")
require("lua.engine_mode")
require("lua.tutorial")
require("lua.bot")

describe("S136 Tutorial narration is not cut off", function()
    local attrs, saved, played, status

    before_each(function()
        _tts_mock.snapshot()
        saved = { MusicPlayer = rawget(_G, "MusicPlayer"), bot_answers = State.bot_answers }
        State.init()
        attrs, played, status = {}, {}, "Play"
        _G.UI.setAttribute = function(id, attr, value)
            attrs[id .. "." .. attr] = value
        end
        _G.printToAll = function() end
        _G.MusicPlayer = setmetatable({
            setCurrentAudioclip = function(clip)
                table.insert(played, clip.url)
            end,
            play = function() end,
        }, {
            __index = function(_, k)
                if k == "player_status" then
                    return status
                end
                return nil
            end,
        })
        Tutorial.on = true
        Tutorial.seen = {}
        Tutorial.current = nil
        Tutorial.voice = true
        Tutorial.AUDIO = {}
        Tutorial._hold = 0
        State.bot_answers = function(pk)
            return pk == "player2"
        end
    end)

    after_each(function()
        _G.MusicPlayer = saved.MusicPlayer
        State.bot_answers = saved.bot_answers
        Tutorial.on = false
        Tutorial._hold = 0
        _tts_mock.restore()
    end)

    local function decision(type_name, pk)
        State.pending_decision = { type = type_name, player_key = pk or "player1" }
    end

    local function ticks_for(key)
        return math.ceil((Tutorial.DURATION[key] + Tutorial.HOLD_MARGIN_S) / Tutorial.TICK_S)
    end

    it("every lesson has a measured clip length", function()
        for key in pairs(Tutorial.LESSONS) do
            assert.is_number(Tutorial.DURATION[key], key)
            assert.is_true(Tutorial.DURATION[key] > 3, key)
        end
    end)

    it("a watched lesson (the bot's turn) is held to the end of its clip, then the next lesson is shown", function()
        decision("action_choose_action", "player2")
        assert.are.equal("bot", Tutorial.refresh())
        assert.are.equal(1, #played)
        -- The engine moves on: the player's prompt arrives while the clip plays.
        decision("action_select_unit", "player1")
        local n = ticks_for("bot")
        for _ = 1, n - 2 do
            assert.are.equal("bot", Tutorial.refresh(), "still the bot lesson while its clip plays")
        end
        assert.are.equal(1, #played, "no second clip started over the first")
        Tutorial.refresh()
        Tutorial.refresh()
        assert.are.equal("activate", Tutorial.refresh())
        assert.are.equal(2, #played)
        assert.are.equal("Activate a unit", attrs["engineTutorialTitle.text"])
    end)

    it("the bot waits while a watched lesson's clip plays, and only then", function()
        decision("action_choose_action", "player2")
        Tutorial.refresh()
        assert.is_true(Tutorial.bot_must_wait())
        for _ = 1, ticks_for("bot") + 1 do
            Tutorial.refresh()
        end
        assert.is_false(Tutorial.bot_must_wait())
    end)

    it("the player's own lesson is cut the moment the player has acted", function()
        decision("action_select_unit", "player1")
        assert.are.equal("activate", Tutorial.refresh())
        assert.is_false(Tutorial.bot_must_wait(), "the bot never waits for a lesson about the player's step")
        -- The player clicked Activate before the clip ended.
        decision("action_choose_action", "player1")
        assert.are.equal("actions", Tutorial.refresh())
        assert.are.equal(2, #played)
    end)

    it("a held lesson gives way to the LATEST lesson, and a skipped one still plays later", function()
        Tutorial.paint("welcome")
        decision("setup_ready", "player1")
        Tutorial.refresh()
        assert.are.equal("welcome", Tutorial.current)
        decision("mulligan", "player1")
        for _ = 1, ticks_for("welcome") + 1 do
            Tutorial.refresh()
        end
        assert.are.equal("mulligan", Tutorial.current)
        assert.is_nil(Tutorial.seen.start, "the skipped lesson was never marked heard")
    end)

    it("the hold does not run down while the clip is still loading", function()
        status = "Loading"
        decision("action_choose_action", "player2")
        Tutorial.refresh()
        decision("action_select_unit", "player1")
        for _ = 1, ticks_for("bot") + 5 do
            Tutorial.refresh()
        end
        assert.are.equal("bot", Tutorial.current)
        status = "Play"
        for _ = 1, ticks_for("bot") + 1 do
            Tutorial.refresh()
        end
        assert.are.equal("activate", Tutorial.current)
    end)

    it("a clip that never loads cannot hold the game for ever", function()
        status = "Loading"
        decision("action_choose_action", "player2")
        Tutorial.refresh()
        decision("action_select_unit", "player1")
        local cap = math.ceil(Tutorial.LOAD_CAP_S / Tutorial.TICK_S) + ticks_for("bot") + 2
        for _ = 1, cap do
            Tutorial.refresh()
        end
        assert.are.equal("activate", Tutorial.current)
        assert.is_false(Tutorial.bot_must_wait())
    end)

    it("with the voice off, or a lesson already heard, nothing is held", function()
        Tutorial.voice = false
        decision("action_choose_action", "player2")
        Tutorial.refresh()
        assert.is_false(Tutorial.bot_must_wait())
        decision("action_select_unit", "player1")
        assert.are.equal("activate", Tutorial.refresh())

        Tutorial.voice = true
        Tutorial.seen = { bot = true }
        decision("action_choose_action", "player2")
        assert.are.equal("bot", Tutorial.refresh())
        assert.is_false(Tutorial.bot_must_wait())
    end)

    it("Bot.tick does nothing while it must wait", function()
        decision("action_choose_action", "player2")
        Tutorial.refresh()
        -- A die in the air makes an unguarded tick answer "rolling".
        local was = Bot._rolling
        Bot._rolling = { decision = State.pending_decision }
        local held = Bot.tick()
        Tutorial._hold = 0
        local free = Bot.tick()
        Bot._rolling = was
        assert.are.equal("idle", held)
        assert.are.equal("rolling", free)
    end)

    it("with a wall clock the hold runs down by real time, not by ticks", function()
        local saved_wall, t = Tutorial.wall, 1000.5
        Tutorial.wall = function()
            return t
        end
        decision("action_choose_action", "player2")
        Tutorial.refresh()
        decision("action_select_unit", "player1")
        -- Three slow ticks, 5 s apart: 15 s of a 15.7 s hold.
        for _ = 1, 3 do
            t = t + 5
            Tutorial.refresh()
        end
        local still = Tutorial.current
        t = t + 1
        Tutorial.refresh()
        local after = Tutorial.current
        Tutorial.wall = saved_wall
        assert.are.equal("bot", still)
        assert.are.equal("activate", after)
    end)

    it("stopping the tips releases the bot", function()
        decision("action_choose_action", "player2")
        Tutorial.refresh()
        Tutorial.stop()
        assert.is_false(Tutorial.bot_must_wait())
    end)
end)
