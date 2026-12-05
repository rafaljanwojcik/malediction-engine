-- S193 review R-S2, the engine-OFF half: a number typed over an engine d20
-- with the Rules engine switched off must leave TTS's default alone (return
-- nothing) and never reach Combat.
--
-- Two gates do this, and each hides the other's removal:
--   * engine_mode.lua's ROUTES row `onObjectNumberTyped = "engine_event"`
--     (disabled -> the dispatcher returns nothing, the engine's never runs);
--   * main.lua's `if EngineMode and EngineMode.enabled ~= true then return nil`.
-- s193_f1_review_spec drives the engine's function with no EngineMode at all,
-- and s95_engine_mode_spec drives the route with a fake engine function, so
-- neither runs the REAL onObjectNumberTyped behind the REAL install() with the
-- switch off. This file does: lua/engine_mode.lua is loaded fresh, install()
-- captures main.lua's function, and the switch is off. Removing BOTH gates
-- turns it red (Blue's typed number on Red's die is then refused online).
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
require("bidding")
require("bridge")
require("terrain")
require("placement")
require("ui")
_G.Setup = _G.Setup or {}
_G.Setup.init_ui = _G.Setup.init_ui or function()
    return ""
end
require("main")

local ENGINE_MODE_PATH = "lua/engine_mode.lua"

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S193 R-S2: onObjectNumberTyped with the engine switched off", function()
    local told, calls, die, saved_globals, saved_typed, saved_names

    local function seat_both()
        local players = {}
        for _, c in ipairs({ "Red", "Blue", "White" }) do
            players[c] = {
                color = c,
                seated = c ~= "White",
                getHandObjects = function()
                    return {}
                end,
            }
        end
        _G.Player = players
    end

    local function red_die()
        local d = _tts_mock.make_object({ guid = "die_red", type = "Dice" })
        d.name = "Die_20"
        d.getColorTint = function()
            return { r = 1, g = 0, b = 0 }
        end
        d.getValue = function()
            return 5
        end
        d.isDestroyed = function()
            return false
        end
        return d
    end

    before_each(function()
        State.init()
        Events.reset()
        EffectRegistry.reset()
        Combat.reset()
        State.placement.stage = "done"
        State.players.player1.color = "Red"
        State.players.player2.color = "Blue"
        seat_both()
        State.set_hot_seat(false)
        told = {}
        _G.printToColor = function(msg, color)
            table.insert(told, { color = color, msg = tostring(msg) })
        end
        die = red_die()

        -- Red's roll is armed: online, Blue's number on it would be refused
        -- and the settle cancelled -- if the engine were on.
        Combat._roll_waiters = {
            player1 = function() end,
        }
        local armed = Combat._roll_waiters.player1

        calls = 0
        saved_typed = Combat._on_die_number_typed
        local real = saved_typed
        Combat._on_die_number_typed = function(...)
            calls = calls + 1
            return real(...)
        end

        -- A fresh EngineMode, installed over the engine's real globals, the way
        -- the build's last statement does. Every name it rebinds is put back.
        saved_names = { "EngineMode", "engineEnabled" }
        saved_globals = {
            EngineMode = { v = rawget(_G, "EngineMode") },
            engineEnabled = { v = rawget(_G, "engineEnabled") },
        }
        dofile(ENGINE_MODE_PATH) -- defines tables only; install() is what rebinds
        for name in pairs(EngineMode.ROUTES) do
            table.insert(saved_names, name)
            saved_globals[name] = { v = rawget(_G, name) }
        end
        EngineMode.install()
        EngineMode.enabled = false
        assert.are.equal(armed, Combat._roll_waiters.player1)
    end)

    after_each(function()
        for _, n in ipairs(saved_names) do
            rawset(_G, n, saved_globals[n].v)
        end
        Combat._on_die_number_typed = saved_typed
        Combat._roll_waiters = {}
        State.set_hot_seat(true)
    end)

    it("returns nothing (TTS's default stands) and never reaches Combat", function()
        local armed = Combat._roll_waiters.player1
        local r = { onObjectNumberTyped(die, "Blue", 20) }
        assert.are.equal(0, #r, "nothing returned: TTS sets the face as usual")
        assert.is_nil(r[1])
        assert.are.equal(0, calls, "Combat._on_die_number_typed is not called")
        assert.are.equal(armed, Combat._roll_waiters.player1, "Red's armed roll is untouched")
        assert.are.same({}, told, "nobody is told anything")
    end)

    it("control: the same typed number with the switch on is refused through the same dispatcher", function()
        EngineMode.enabled = true
        assert.is_true(onObjectNumberTyped(die, "Blue", 20) == true)
        assert.are.equal(1, calls)
    end)
end)
