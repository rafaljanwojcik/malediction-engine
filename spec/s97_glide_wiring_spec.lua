-- S97 glide review MAJOR-2, the wiring half: a save / rewind / script reload
-- taken mid-glide brings a standee back LOCKED (the glide locks it, TTS saves
-- the lock with the object). onLoad and the logical reset unlock every bound
-- unit standee. The sweep itself: spec/s97_glide_spec.lua GL16.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("phases")
require("bidding")
require("movement")
require("geometry")
require("engagement")
require("combat")
require("effects.templates")
require("effects.resolution")
require("actions")
require("endgame")
require("effects.spells")
require("effects.spells_swift")
require("effects.legacies")
require("effects.skills")
require("terrain")
require("placement")
require("hud_compat")
require("bridge")
require("ui")
require("setup")
require("setup_compat")
require("test_harness")
require("main")

describe("S97 MAJOR-2: unit standees are unlocked on load and on the logical reset", function()
    before_each(function()
        _tts_mock.snapshot()
        State.init()
    end)
    after_each(function()
        _tts_mock.restore()
    end)

    it("W1. onLoad runs the reconcile sweep (unlock + move to the unit)", function()
        local calls = 0
        Bridge.reconcile_unit_standees = function()
            calls = calls + 1
        end
        pcall(onLoad, "")
        assert.are.equal(1, calls)
    end)

    it("W2. Setup.reset_logical_state sweeps while State.units can still name the standees", function()
        State.add_test_unit({ unit_id = "u", guid = "g", position = { 0, 1, 0 } })
        local saw_units = nil
        Bridge.unlock_unit_standees = function()
            saw_units = next(State.units) ~= nil
        end
        pcall(Setup.reset_logical_state)
        assert.is_true(saw_units, "called, before State.init() wiped the units")
    end)

    it("W4. Setup.handover_to_manual settles the walkers while State still has the units", function()
        State.add_test_unit({ unit_id = "u", guid = "g", position = { 0, 1, 0 } })
        local saw_units = nil
        Bridge.settle_standee_walks = function()
            saw_units = next(State.units) ~= nil
        end
        pcall(Setup.handover_to_manual)
        assert.is_true(saw_units, "called, before the logical reset")
    end)

    it("W5. Bridge.reset_session_caches does NOT settle (a new game must not pull standees from the trays)", function()
        local calls = 0
        Bridge.settle_standee_walks = function()
            calls = calls + 1
        end
        Bridge.reconcile_unit_standees = function()
            calls = calls + 1
        end
        pcall(Bridge.reset_session_caches)
        assert.are.equal(0, calls)
    end)

    it("W3. Bridge.reset_session_caches drops the standee walkers", function()
        Bridge._standee_walks = { g = { busy = true, queue = {} } }
        pcall(Bridge.reset_session_caches)
        assert.is_false(Bridge.standee_in_motion("g"))
    end)
end)
