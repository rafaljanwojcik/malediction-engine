-- S247: Tabletop Simulator 2.0 (v20.0, 2026-12-15).
--
--   T1  Placement no longer writes TTS's own Turns.turn_color: on 2.0 a turn
--       colour puts a large "End Turn" button over the table although Turns
--       are off. The engine's active player is still mirrored.
--   T2  The Lesson panel starts right of 2.0's tool column (160 px with its
--       labels; the old one was 48).
--   T3  The "Start the Game" button keeps a width that fits its label.
require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("movement")
require("geometry")
require("engagement")
require("hud_compat")
require("combat")
require("phases")
require("bridge")
require("placement")
require("ui")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S247 T1: the placement turn does not touch TTS Turns", function()
    it("mirrors the engine's active player and leaves Turns.turn_color alone", function()
        local saved_turns, saved_placement, saved_active = _G.Turns, State.placement, State.active_player
        local writes = {}
        _G.Turns = setmetatable({}, {
            __newindex = function(_, k, v)
                writes[#writes + 1] = tostring(k) .. "=" .. tostring(v)
            end,
        })
        State.placement = { turn = 2 }
        Placement._set_tts_turn_indicator()
        local active = State.active_player
        _G.Turns, State.placement, State.active_player = saved_turns, saved_placement, saved_active
        assert.are.equal("player2", active)
        assert.are.same({}, writes)
    end)
end)

describe("S247 T2: the Lesson panel clears the 2.0 tool column", function()
    it("is anchored upper left, at least 170 px in", function()
        local f = assert(io.open("lua/ui.lua", "r"))
        local src = f:read("*a")
        f:close()
        local tag = assert(src:match('<Panel id="engineLessonPanel".->'))
        assert.is_truthy(tag:find('rectAlignment="UpperLeft"', 1, true))
        local x = tonumber(tag:match('offsetXY="(%-?%d+) '))
        assert.is_true(x ~= nil and x >= 170, "offset x = " .. tostring(x))
    end)
end)

describe("S247 T3: the setup prompt's button is not squeezed", function()
    it("ends with a minimum width that fits 'Start the Game', and the next prompt resets it", function()
        local saved = UI.setAttribute
        local last = {}
        rawset(UI, "setAttribute", function(id, key, value)
            last[id .. "." .. key] = value
        end)
        UI_Decision._show_setup_ready({})
        local at_ready = tonumber(last["enginePromptBtn1.minWidth"])
        local label = last["enginePromptBtn1.text"]
        UI_Decision._show_mulligan({ player_key = "player1", context = { hand = {} } })
        local after = tonumber(last["enginePromptBtn1.minWidth"])
        rawset(UI, "setAttribute", saved)
        assert.are.equal("Start the Game", label)
        assert.is_true(at_ready ~= nil and at_ready >= 120, "minWidth = " .. tostring(at_ready))
        assert.are.equal(0, after)
    end)
end)
