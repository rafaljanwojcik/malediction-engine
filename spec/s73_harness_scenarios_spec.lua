-- S73 (register RP-11): the in-TTS scenarios for Mystic Reverberation
-- (lua/test_harness.lua, s73.*), run headless so a mutation of the gate, the
-- class dispatch or the replay turns them red under busted too.
-- State._on_pending_decision is nil here (only main.lua's onLoad wires it), so
-- the prompts stay pending and each scenario answers them through
-- State.resolve_decision, as the HUD does.

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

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
require("effects.mystic_reverberation")
require("terrain")
require("placement")
require("hud_compat")
require("bridge")
require("ui")
require("setup")
require("setup_compat")
require("test_harness")
require("flow")
require("main")

local NAMES = {
    "s73.mr_trample",
    "s73.mr_healing_light",
    "s73.mr_decline",
}

local function failed_labels(row)
    local out = {}
    for _, a in ipairs(row.assertions or {}) do
        if not a.passed then
            table.insert(out, tostring(a.label) .. " (expected " .. a.expected .. ", got " .. a.actual .. ")")
        end
    end
    return table.concat(out, "; ")
end

describe("S73: the s73.* harness scenarios run headless", function()
    for _, name in ipairs(NAMES) do
        it(name, function()
            assert.is_not_nil(TestRunner._tests[name], "registered")
            local res = TestRunner.run(name)
            local row = res.results[1]
            assert.is_nil(row.error, tostring(row.error))
            assert.is_true(#(row.assertions or {}) >= 5, "the body ran its assertions")
            assert.is_true(row.passed, failed_labels(row))
            assert.is_nil(State.pending_decision, "the harness left nothing pending")
        end)
    end
end)
