-- 2026-12-11 (owner): the landing menu (engineLanding) takes the place of the
-- mod's mainMenu and of the engine's vs-bot panel.
require("spec.tts_mock")
require("lua.config")
require("lua.state")
require("lua.events")
require("lua.ui")
require("lua.setup")

local function landing_xml()
    local xml = UI_Engine.get_xml()
    local s = assert(xml:find('<Panel id="engineLanding"', 1, true), "engineLanding is declared")
    local e = assert(xml:find("<!-- S99", s, true))
    return xml:sub(s, e - 1), xml
end

describe("S233 landing menu", function()
    local writes
    before_each(function()
        writes = {}
        _G.UI.setAttribute = function(id, attr, value)
            writes[#writes + 1] = id .. "." .. attr .. "=" .. tostring(value)
        end
    end)

    it("L1. offers the three ways to play and the three levels, each through its start handler", function()
        local xml = landing_xml()
        for _, h in ipairs({
            "onLandingLearn",
            "onLandingFriend",
            "onLandingBots",
            "onLandingHome",
            "setupVsBotEasy",
            "setupVsBotHard",
            "setupVsAgent",
            "onEngineAboutOpen",
        }) do
            assert.is_truthy(xml:find('onClick="' .. h .. '"', 1, true), h)
        end
        local titles = { "LEARN TO PLAY", "PLAY VS FRIEND", "PLAY VS BOT", "EASY", "NORMAL", "HARD: CLAUDE" }
        for _, words in ipairs(titles) do
            assert.is_truthy(xml:find('text="' .. words .. '"', 1, true), words)
        end
    end)

    it("L2. every image it names is an asset the engine registers", function()
        local xml = landing_xml()
        local known = {}
        for _, a in ipairs(Setup.faction_assets()) do
            known[a.name] = true
        end
        local n = 0
        for name in xml:gmatch('image="([%w_]+)"') do
            assert.is_true(known[name] == true, name)
            n = n + 1
        end
        -- AMENDED S353 (the owner's Deck Analyser card): 6 -> 7, the fourth home card's picture
        assert.are.equal(7, n)
    end)

    it("L3. is up from the first frame, and the old vs-bot panel is not", function()
        local xml, all = landing_xml()
        assert.is_truthy(xml:match('^<Panel id="engineLanding"[^>]-active="true"'))
        assert.is_truthy(all:match('<Panel id="engineVsBotMenu"[^>]-active="false"'))
    end)

    it("L4. set_vs_bot_menu shows the landing on its home page and keeps the old panel hidden", function()
        UI_Engine.set_vs_bot_menu(true)
        local joined = table.concat(writes, "\n")
        assert.is_truthy(joined:find("engineVsBotMenu.active=false", 1, true))
        assert.is_truthy(joined:find("engineLanding.active=true", 1, true))
        assert.is_truthy(joined:find("engineLandingHome.active=true", 1, true))
        assert.is_truthy(joined:find("engineLandingBots.active=false", 1, true))
        writes = {}
        UI_Engine.set_vs_bot_menu(false)
        assert.is_truthy(table.concat(writes, "\n"):find("engineLanding.active=false", 1, true))
    end)

    it("L5. Play vs Bot opens the level page and Back returns", function()
        _G.onLandingBots()
        local joined = table.concat(writes, "\n")
        assert.is_truthy(joined:find("engineLandingBots.active=true", 1, true))
        assert.is_truthy(joined:find("engineLandingHome.active=false", 1, true))
        writes = {}
        _G.onLandingHome()
        assert.is_truthy(table.concat(writes, "\n"):find("engineLandingHome.active=true", 1, true))
    end)

    it("L7. the music plays while the menu is open, pauses when it closes, and the switch turns it off", function()
        local log = {}
        local mp = {
            setCurrentAudioclip = function(c)
                log[#log + 1] = "clip " .. c.url
            end,
            play = function()
                log[#log + 1] = "play"
            end,
            pause = function()
                log[#log + 1] = "pause"
            end,
        }
        rawset(_G, "MusicPlayer", mp)
        UI_Engine.menu_music_on, UI_Engine._menu_music_playing = true, false
        UI_Engine.set_vs_bot_menu(true)
        UI_Engine.set_vs_bot_menu(true)
        assert.are.same({ "clip " .. UI_Engine.MENU_MUSIC_URL, "play" }, log)
        assert.is_true(mp.repeat_track)
        UI_Engine.set_vs_bot_menu(false)
        assert.are.equal("pause", log[3])
        assert.is_false(mp.repeat_track)
        UI_Engine.set_vs_bot_menu(true)
        assert.are.equal("play", log[5])
        _G.onLandingMusic()
        assert.are.equal("pause", log[6])
        assert.is_truthy(table.concat(writes, "\n"):find("engineLandingMusicBtn.text=Music: off", 1, true))
        UI_Engine.set_vs_bot_menu(false)
        UI_Engine.set_vs_bot_menu(true)
        assert.are.equal(6, #log)
        _G.onLandingMusic()
        assert.are.equal("play", log[8])
        rawset(_G, "MusicPlayer", nil)
        UI_Engine._menu_music_playing = false
    end)

    it("L8. a load starts the music only after a delay, and not when the menu closed meanwhile", function()
        local log, timers = {}, {}
        rawset(_G, "MusicPlayer", {
            setCurrentAudioclip = function() end,
            play = function()
                log[#log + 1] = "play"
            end,
            pause = function()
                log[#log + 1] = "pause"
            end,
        })
        local old_wait = rawget(_G, "Wait")
        rawset(_G, "Wait", {
            time = function(fn, s)
                timers[#timers + 1] = { fn, s }
            end,
        })
        UI_Engine.menu_music_on, UI_Engine._menu_music_playing, UI_Engine.landing_open = true, false, true
        UI_Engine.set_engine_switch(true)
        assert.are.equal(0, #log)
        assert.are.equal(UI_Engine.MENU_MUSIC_LOAD_DELAY_S, timers[1][2])
        UI_Engine.set_vs_bot_menu(false) -- a game in progress closes the menu during the load
        timers[1][1]()
        assert.are.equal(0, #log)
        UI_Engine.landing_open = true
        timers[1][1]()
        assert.are.same({ "play" }, log)
        rawset(_G, "Wait", old_wait)
        rawset(_G, "MusicPlayer", nil)
        UI_Engine._menu_music_playing = false
    end)

    -- S244 (intended change): Learn to Play now opens its own page; its two
    -- cards start the Lessons and the guided first game (the old Tutorial).
    it("L6. Learn opens its page, whose cards start Lessons and the old Tutorial; Friend is unchanged", function()
        local calls = {}
        local old_t, old_v, old_l = rawget(_G, "setupTutorial"), rawget(_G, "setupVeteran"), rawget(_G, "setupLessons")
        _G.setupTutorial = function(p)
            calls[#calls + 1] = { "tutorial", p }
        end
        _G.setupVeteran = function(p, a, b)
            calls[#calls + 1] = { "veteran", p, a, b }
        end
        _G.setupLessons = function(p)
            calls[#calls + 1] = { "lessons", p }
        end
        _G.onLandingLearn("P")
        assert.are.same({}, calls)
        local joined = table.concat(writes, "\n")
        assert.is_truthy(joined:find("engineLandingLearnPage.active=true", 1, true))
        assert.is_truthy(joined:find("engineLandingHome.active=false", 1, true))
        _G.onLandingLessons("P")
        _G.onLandingGuided("P")
        _G.onLandingFriend("P")
        _G.setupTutorial, _G.setupVeteran, _G.setupLessons = old_t, old_v, old_l
        assert.are.same({ { "lessons", "P" }, { "tutorial", "P" }, { "veteran", "P", "", "startPrecon" } }, calls)
        writes = {}
        _G.onLandingHome()
        joined = table.concat(writes, "\n")
        assert.is_truthy(joined:find("engineLandingLearnPage.active=false", 1, true))
        assert.is_truthy(joined:find("engineLandingHome.active=true", 1, true))
    end)

    it("L9. the Learn page names the Lessons and the guided game, each through its start handler", function()
        local xml = landing_xml()
        assert.is_truthy(xml:find('onClick="onLandingLessons"', 1, true))
        assert.is_truthy(xml:find('onClick="onLandingGuided"', 1, true))
        assert.is_truthy(xml:find('text="LESSONS"', 1, true))
        assert.is_truthy(xml:find('text="GUIDED FIRST GAME"', 1, true))
    end)
end)
