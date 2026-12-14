-- S99 (owner's backlog item 6): the Tutorial, a guided first game.
-- lua/tutorial.lua: a tips panel that explains the prompt the player is looking
-- at, chosen from live game state (a coach, not a script).
require("spec.tts_mock")
require("lua.config")
require("lua.state")
require("lua.events")
require("lua.flow")
require("lua.ui")
require("lua.engine_mode")
require("lua.tutorial")

describe("S99 Tutorial", function()
    local attrs, saved, waits

    before_each(function()
        _tts_mock.snapshot()
        saved = { Bot = rawget(_G, "Bot"), MusicPlayer = rawget(_G, "MusicPlayer"), bot_answers = State.bot_answers }
        State.init()
        attrs, waits = {}, {}
        _G.UI.setAttribute = function(id, attr, value)
            attrs[id .. "." .. attr] = value
        end
        _G.Wait = {
            time = function(fn, secs)
                table.insert(waits, { fn = fn, secs = secs })
            end,
        }
        _G.printToAll = function() end
        Tutorial.on = false
        Tutorial.seen = {}
        Tutorial.current = nil
        Tutorial.voice = true
        Tutorial.AUDIO = {}
        -- Blue is the bot, as the Tutorial start makes it.
        State.bot_answers = function(pk)
            return pk == "player2"
        end
    end)

    after_each(function()
        _G.Bot = saved.Bot
        _G.MusicPlayer = saved.MusicPlayer
        State.bot_answers = saved.bot_answers
        Tutorial.on = false
        Tutorial.AUDIO = {}
        _tts_mock.restore()
    end)

    local function decision(type_name, pk)
        State.pending_decision = { type = type_name, player_key = pk or "player1" }
    end

    describe("the lessons", function()
        it("every mapped key has a lesson", function()
            for t, key in pairs(Tutorial.BY_TYPE) do
                assert.is_table(Tutorial.LESSONS[key], t .. " -> " .. key)
            end
            for _, row in ipairs(Tutorial.BY_PREFIX) do
                assert.is_table(Tutorial.LESSONS[row[2]], row[1] .. " -> " .. row[2])
            end
            for _, key in ipairs({ "welcome", "bot", "bot_placing", "terrain", "husks", "effect", "over" }) do
                assert.is_table(Tutorial.LESSONS[key], key)
            end
        end)

        it(
            "every lesson has a title and a body that fit the panel, in plain ASCII with no XML metacharacter",
            function()
                for key, l in pairs(Tutorial.LESSONS) do
                    assert.is_true(type(l.title) == "string" and #l.title > 0 and #l.title <= 30, key .. " title")
                    assert.is_true(type(l.body) == "string" and #l.body > 40, key .. " body")
                    assert.is_true(#l.body <= 620, key .. " body is " .. #l.body .. " characters")
                    assert.is_nil((l.title .. l.body):find("[\128-\255]"), key .. " is ASCII")
                    assert.is_nil((l.title .. l.body):find("[<>&]"), key .. " has no XML metacharacter")
                end
            end
        )

        it("every lesson is reachable: some mapping, or a rule in lesson_key, names it", function()
            local named = { welcome = true, bot = true, bot_placing = true, terrain = true, husks = true }
            named.effect, named.over = true, true
            for _, key in pairs(Tutorial.BY_TYPE) do
                named[key] = true
            end
            for _, row in ipairs(Tutorial.BY_PREFIX) do
                named[row[2]] = true
            end
            for key in pairs(Tutorial.LESSONS) do
                assert.is_true(named[key] == true, key .. " is never shown")
            end
        end)

        it("every decision type the flow census knows gets a lesson for the human seat", function()
            local specific = 0
            for t in pairs(Flow.CLASS) do
                decision(t)
                local key = Tutorial.lesson_key()
                assert.is_table(Tutorial.LESSONS[key], t)
                if key ~= "effect" then
                    specific = specific + 1
                end
            end
            assert.is_true(specific >= 25, "the core flow has its own lessons: " .. specific)
        end)

        it("BY_TYPE names only types the engine raises (the census, plus the picker types outside it)", function()
            local outside = {
                deploy_equip_target = true,
                deploy_swap_source = true,
                deploy_swap_target = true,
                action_charge_pick_target = true,
                initiative_bid_holder = true,
                action_use_fang = true,
                action_use_spelleater = true,
                everkeep_reliquary = true,
            }
            for t in pairs(Tutorial.BY_TYPE) do
                assert.is_true(Flow.CLASS[t] ~= nil or outside[t] == true, t)
            end
        end)
    end)

    describe("Tutorial.lesson_key", function()
        local cases = {
            { "setup_ready", "start" },
            { "setup_bid_tiebreak_roll", "roll" },
            { "mulligan", "mulligan" },
            { "setup_bid", "bid" },
            { "deployment_zone_choice", "zone" },
            { "deploy_select", "deploy" },
            { "deploy_place", "deploy_place" },
            { "deploy_equip_select", "equip" },
            { "action_select_unit", "activate" },
            { "action_choose_action", "actions" },
            { "die_roll", "attack_roll" },
            { "retaliation_offer", "retaliation" },
            { "swift_reaction", "swift" },
            { "relic_claim", "relic" },
            { "initiative_bid_challenger", "initiative" },
            { "action_select_spell_target", "spell" },
            { "action_select_spell_slot_position", "spell" },
            { "action_select_skill_reforge_item", "skill" },
            { "action_granted_move", "granted" },
            { "jinx_discard", "effect" },
            { "a_type_added_next_year", "effect" },
        }
        for _, c in ipairs(cases) do
            it(c[1] .. " -> " .. c[2], function()
                decision(c[1])
                assert.are.equal(c[2], Tutorial.lesson_key())
            end)
        end

        it("a prompt the BOT answers is the bot's turn, whatever its type", function()
            decision("action_choose_action", "player2")
            assert.are.equal("bot", Tutorial.lesson_key())
        end)

        it("a finished game outranks a leftover prompt", function()
            decision("action_choose_action")
            State.game_result = { winner = "player1" }
            assert.are.equal("over", Tutorial.lesson_key())
        end)

        describe("placement (no decision pending)", function()
            before_each(function()
                State.pending_decision = nil
                State.players.player1.deck = { "a", "b" }
            end)

            it("the player's terrain turn", function()
                State.placement = { stage = "terrain_1", turn = 1 }
                assert.are.equal("terrain", Tutorial.lesson_key())
            end)

            it("the player's husk turn", function()
                State.placement = { stage = "husks", turn = 1 }
                assert.are.equal("husks", Tutorial.lesson_key())
            end)

            it("the bot's turn to place", function()
                State.placement = { stage = "terrain_2", turn = 2 }
                assert.are.equal("bot_placing", Tutorial.lesson_key())
            end)

            it("before the decks are in, the stage is only the layout: welcome", function()
                State.players.player1.deck = {}
                State.placement = { stage = "terrain_size_large", turn = 1 }
                assert.are.equal("welcome", Tutorial.lesson_key())
            end)

            it("placement done and nothing pending: nothing new to say", function()
                State.placement = { stage = "done", turn = 1 }
                assert.is_nil(Tutorial.lesson_key())
            end)
        end)
    end)

    describe("the panel", function()
        it("is declared hidden, upper left, with a title, a body and a Hide button", function()
            local xml = UI_Engine.get_xml()
            local at = xml:find('<Panel id="engineTutorialPanel"', 1, true)
            assert.is_truthy(at)
            local panel = xml:sub(at, xml:find("</Panel>", at, true))
            assert.is_truthy(panel:find('active="false"', 1, true))
            assert.is_truthy(panel:find('rectAlignment="UpperLeft"', 1, true))
            assert.is_truthy(panel:find('id="engineTutorialTitle"', 1, true))
            assert.is_truthy(panel:find('id="engineTutorialBody"', 1, true))
            assert.is_truthy(panel:find('onClick="onTutorialHide"', 1, true))
            assert.is_nil(panel:find("[\128-\255]"))
        end)

        it("the menu has a Tutorial button that starts it, routed as an engine-on start", function()
            local xml = UI_Engine.get_xml()
            local at = xml:find('id="engineTutorialBtn"', 1, true)
            assert.is_truthy(at)
            assert.is_truthy(xml:find('onClick="setupTutorial"', at, true))
            assert.are.equal("engine_on", EngineMode.ROUTES.setupTutorial)
        end)

        it("refresh paints the lesson for the game as it stands, once per change", function()
            Tutorial.on = true
            decision("mulligan")
            local writes = 0
            local real = _G.UI.setAttribute
            _G.UI.setAttribute = function(id, attr, value)
                writes = writes + 1
                real(id, attr, value)
            end

            assert.are.equal("mulligan", Tutorial.refresh())
            assert.are.equal(Tutorial.LESSONS.mulligan.title, attrs["engineTutorialTitle.text"])
            assert.are.equal(Tutorial.LESSONS.mulligan.body, attrs["engineTutorialBody.text"])
            local after_first = writes
            Tutorial.refresh()
            assert.are.equal(after_first, writes, "the same lesson is not painted again")

            decision("setup_bid")
            Tutorial.refresh()
            assert.are.equal(Tutorial.LESSONS.bid.title, attrs["engineTutorialTitle.text"])
        end)

        it("keeps the last lesson when the game has nothing new to say", function()
            Tutorial.on = true
            decision("mulligan")
            Tutorial.refresh()
            State.pending_decision = nil
            State.placement = { stage = "done" }
            assert.are.equal("mulligan", Tutorial.refresh())
        end)

        it("does nothing while the tutorial is off", function()
            decision("mulligan")
            assert.is_nil(Tutorial.refresh())
            assert.is_nil(attrs["engineTutorialTitle.text"])
        end)
    end)

    describe("voice", function()
        local played
        local shipped_base

        before_each(function()
            played = {}
            -- S102: the mod ships with a hosted clip folder. These examples
            -- pin the MECHANISM (table entry, base, voice switch), so each
            -- starts with no base and sets the one it tests; the shipped
            -- value is pinned in the AUDIO_BASE example below.
            shipped_base = Tutorial.AUDIO_BASE
            Tutorial.AUDIO_BASE = ""
            _G.MusicPlayer = {
                setCurrentAudioclip = function(clip)
                    table.insert(played, clip.url)
                end,
                play = function() end,
            }
            Tutorial.on = true
        end)

        after_each(function()
            Tutorial.AUDIO_BASE = shipped_base
        end)

        it("a lesson with a clip plays it the first time it comes up, and only then", function()
            Tutorial.AUDIO.mulligan = "https://example.invalid/mulligan.mp3"
            decision("mulligan")
            Tutorial.refresh()
            decision("setup_bid")
            Tutorial.refresh()
            decision("mulligan")
            Tutorial.refresh()
            assert.are.same({ "https://example.invalid/mulligan.mp3" }, played)
        end)

        it("no clip, no call; voice off, no call", function()
            decision("mulligan")
            Tutorial.refresh()
            assert.are.equal(0, #played)
            Tutorial.AUDIO.bid = "https://example.invalid/bid.mp3"
            Tutorial.voice = false
            decision("setup_bid")
            Tutorial.refresh()
            assert.are.equal(0, #played)
        end)

        it("AUDIO_BASE gives every lesson a clip named after its key; AUDIO still wins for a key it names", function()
            local keep = Tutorial.AUDIO_BASE
            Tutorial.AUDIO_BASE = "https://example.invalid/voice/"
            Tutorial.AUDIO.bid = "https://example.invalid/other.mp3"
            decision("mulligan")
            Tutorial.refresh()
            decision("setup_bid")
            Tutorial.refresh()
            Tutorial.AUDIO_BASE = keep
            assert.are.same(
                { "https://example.invalid/voice/mulligan.mp3", "https://example.invalid/other.mp3" },
                played
            )
            assert.is_nil(Tutorial.audio_url("mulligan"), "no base, no table entry: no clip")
            -- S102: the clips are hosted; the shipped base is a folder URL (it
            -- ends in "/"), over https, and every lesson has a clip under it.
            assert.is_truthy(shipped_base:match("^https://[%w%._/%-]+/$"), "ships with a hosted folder URL")
            Tutorial.AUDIO.bid = nil
            Tutorial.AUDIO_BASE = shipped_base
            for key in pairs(Tutorial.LESSONS) do
                assert.are.equal(shipped_base .. key .. ".mp3", Tutorial.audio_url(key))
            end
        end)

        it("a player that throws does not stop the lesson being shown", function()
            _G.MusicPlayer.setCurrentAudioclip = function()
                error("no audio device")
            end
            Tutorial.AUDIO.mulligan = "https://example.invalid/mulligan.mp3"
            decision("mulligan")
            assert.has_no.errors(Tutorial.refresh)
            assert.are.equal(Tutorial.LESSONS.mulligan.title, attrs["engineTutorialTitle.text"])
        end)
    end)

    describe("start and stop", function()
        local calls

        before_each(function()
            calls = {}
            _G.Bot = {
                -- the real one ends a running tutorial first (lua/bot.lua)
                setup_vs_bot = function(player, level)
                    Tutorial.stop()
                    table.insert(calls, "vs_bot:" .. tostring(level) .. ":" .. tostring(player))
                end,
            }
            _G.onSeekerRed_sigrith = function()
                table.insert(calls, "red")
            end
            _G.onSeekerBlue_auric = function()
                table.insert(calls, "blue")
            end
            _G.onConfirmSeekers = function()
                table.insert(calls, "confirm")
            end
        end)

        after_each(function()
            _G.onSeekerRed_sigrith, _G.onSeekerBlue_auric, _G.onConfirmSeekers = nil, nil, nil
        end)

        it("starts the EASY vs-Bot game, shows the panel with the welcome, and is on afterwards", function()
            Tutorial.start("the player")
            assert.are.equal("vs_bot:easy:the player", calls[1])
            assert.is_true(Tutorial.on)
            assert.are.equal("true", attrs["engineTutorialPanel.active"])
            assert.are.equal(Tutorial.LESSONS.welcome.title, attrs["engineTutorialTitle.text"])
        end)

        it("picks and confirms the fixed seekers a moment later, in that order", function()
            Tutorial.start(nil)
            assert.are.equal(1, #calls, "not in the same call as the start")
            local pick = nil
            for _, w in ipairs(waits) do
                if w.secs == 1.0 then
                    pick = w.fn
                end
            end
            assert.is_function(pick)
            pick()
            assert.are.same({ "red", "blue", "confirm" }, { calls[2], calls[3], calls[4] })
        end)

        it("a tutorial stopped before the pick fires picks nothing", function()
            Tutorial.start(nil)
            local pick = waits[1].fn
            Tutorial.stop()
            pick()
            assert.are.equal(1, #calls)
        end)

        it("stop hides the panel, and the timer of the stopped run ends", function()
            Tutorial.start(nil)
            local n = #waits
            Tutorial.stop()
            assert.is_false(Tutorial.on)
            assert.are.equal("false", attrs["engineTutorialPanel.active"])
            for i = 1, n do
                waits[i].fn()
            end
            assert.are.equal(n, #waits, "no timer was re-armed")
        end)

        it("the timer re-arms itself while the tutorial is on", function()
            Tutorial.start(nil)
            local loop = nil
            for _, w in ipairs(waits) do
                if w.secs == Tutorial.TICK_S then
                    loop = w.fn
                end
            end
            assert.is_function(loop)
            local n = #waits
            loop()
            assert.are.equal(n + 1, #waits)
        end)

        -- S244 (intended change): the old line named a "Tutorial button on the
        -- main menu" that is not on screen during a game; it now names the real
        -- way back (Learn to Play on the menu, a new guided game).
        it("Hide tips stops it and says how to get the tips back", function()
            local said = {}
            _G.printToAll = function(m)
                table.insert(said, m)
            end
            Tutorial.start(nil)
            Tutorial.on_hide_click()
            assert.is_false(Tutorial.on)
            assert.is_truthy(said[1]:find("Learn to Play", 1, true))
            assert.is_falsy(said[1]:find("brings them back", 1, true))
        end)
    end)
end)
