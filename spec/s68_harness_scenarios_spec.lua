-- S68 S4: the three in-TTS reload scenarios (lua/test_harness.lua, s68r.*),
-- run headless so a mutation of lua/flow.lua turns them red under busted too.
--
-- Two differences from the live VM, both deliberate:
--   * JSON: the mock's encode turns every table into "{}" (a round trip would
--     carry nothing), so a deep-copying stand-in is installed for the run -- in
--     TTS the scenarios go through MoonSharp's real JSON, which is the point of
--     having them in the harness at all.
--   * State._on_pending_decision is nil here (only main.lua's onLoad wires it),
--     so the prompts are raised but not rendered.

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

local function deep(v)
    if type(v) ~= "table" then
        return v
    end
    local out = {}
    for k, x in pairs(v) do
        out[k] = deep(x)
    end
    return out
end

---Refuse what strict JSON cannot carry (a function or userdata anywhere).
local function check(v, path)
    local t = type(v)
    if t == "function" or t == "userdata" or t == "thread" then
        error("JSON.encode: " .. t .. " at " .. path)
    end
    if t == "table" then
        for k, x in pairs(v) do
            check(x, path .. "." .. tostring(k))
        end
    end
end

local function install_json()
    local store = {}
    local n = 0
    _G.JSON.encode = function(v)
        check(v, "save")
        n = n + 1
        local key = "S4JSON#" .. n
        store[key] = deep(v)
        return key
    end
    _G.JSON.decode = function(s)
        local v = store[s]
        if v == nil then
            return nil
        end
        return deep(v)
    end
end

local function failed_labels(row)
    local out = {}
    for _, a in ipairs(row.assertions or {}) do
        if not a.passed then
            table.insert(out, tostring(a.label) .. " (expected " .. a.expected .. ", got " .. a.actual .. ")")
        end
    end
    return table.concat(out, "; ")
end

describe("S68 S4: the s68r.* harness scenarios run headless", function()
    for _, name in ipairs({ "s68r.action_menu", "s68r.deploy_placing", "s68r.die_roll_refund" }) do
        it(name, function()
            install_json()
            assert.is_not_nil(TestRunner._tests[name], "registered")
            local res = TestRunner.run(name)
            local row = res.results[1]
            assert.is_nil(row.error, tostring(row.error))
            assert.is_true(#(row.assertions or {}) > 5, "the body ran its assertions")
            assert.is_true(row.passed, failed_labels(row))
            assert.is_nil(Flow._record, "the live record is put back (nil)")
            assert.is_nil(State.pending_decision, "the harness left nothing pending")
        end)

        -- The live slots must neither leak INTO the sandbox's save (a set
        -- Flow._record makes Flow.capture return it unchanged; an armed spell
        -- drop is recorded and then released -- a real card moved) nor be
        -- lost: each is cleared for the body and given back by identity.
        it(name .. " -- a live Flow._record / spell drop is isolated and given back", function()
            install_json()
            local live_record = { v = 1, pending = { type = "overwatch", class = "B", player_key = "player2" } }
            local live_drop = { guid = "live_card", player_key = "player1", card_name = "Shatter" }
            Flow._record = live_record
            Bridge._pending_spell_drop = live_drop
            local released = 0
            Bridge.release_spell_drop = function()
                released = released + 1
            end
            Bridge.move_card_to_discard = function()
                released = released + 1
            end
            local row = TestRunner.run(name).results[1]
            assert.is_true(row.passed, tostring(row.error) .. " " .. failed_labels(row))
            assert.are.equal(live_record, Flow._record, "the live record is given back")
            assert.are.equal(live_drop, Bridge._pending_spell_drop, "the live spell drop is given back")
            assert.are.equal(0, released, "the live spell drop was never released nor discarded")
        end)
    end

    -- R11: the scenario reload stands in for a fresh VM, so its bus is the one
    -- onLoad captured (Setup._pristine_events -- the module-load handler set,
    -- which a fresh VM has), not an EMPTY one; and the open reaction window, a
    -- file-local a fresh VM does not have, is cleared. Observed from inside the
    -- reload (TestRunner restores the bus after the scenario).
    it("H-R11. the reload restores the pristine bus (not an empty one) and clears the open reaction", function()
        install_json()
        local pristine0 = Setup._pristine_events
        Events.on("on_hr11_sentinel", function() end, { source_id = "hr11_sentinel" })
        Setup._pristine_events = Events.snapshot()
        Events.off("hr11_sentinel")
        local cleared = 0
        local real_clear = SpellsSwift.clear_open_reaction
        SpellsSwift.clear_open_reaction = function(...)
            cleared = cleared + 1
            return real_clear(...)
        end
        local at_settle = {}
        local real_settle = Flow.settle_logical
        Flow.settle_logical = function(...)
            table.insert(at_settle, {
                sentinel = Events._handlers_by_source["hr11_sentinel"] ~= nil,
                cleared = cleared,
            })
            return real_settle(...)
        end
        local ok, res = pcall(TestRunner.run, "s68r.action_menu")
        Flow.settle_logical = real_settle
        SpellsSwift.clear_open_reaction = real_clear
        Setup._pristine_events = pristine0
        assert.is_true(ok, tostring(res))
        local row = res.results[1]
        assert.is_true(row.passed, tostring(row.error) .. " " .. failed_labels(row))
        assert.is_true(#at_settle >= 1, "the scenario reloaded")
        for _, s in ipairs(at_settle) do
            assert.is_true(s.sentinel, "the pristine handler set is in place for the reload")
            assert.is_true(s.cleared >= 1, "the open reaction is cleared before the reload's settle")
        end
    end)
end)
