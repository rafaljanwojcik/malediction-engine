-- S71 D-22: the in-TTS scenarios for the converted emitters and the queued
-- trigger kinds (lua/test_harness.lua, s71.*), run headless so a mutation of
-- the drains or the queueing turns them red under busted too.
-- State._on_pending_decision is nil here (only main.lua's onLoad wires it), so
-- the prompts are raised and answered by the scenario's own auto-resolver.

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

local NAMES = { "s71.smite_counterattack", "s71.energy_drain_vs_recoil_order", "s71.regen_vs_fumes_side" }

local function failed_labels(row)
    local out = {}
    for _, a in ipairs(row.assertions or {}) do
        if not a.passed then
            table.insert(out, tostring(a.label) .. " (expected " .. a.expected .. ", got " .. a.actual .. ")")
        end
    end
    return table.concat(out, "; ")
end

describe("S71 D-22: the s71.* harness scenarios run headless", function()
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
