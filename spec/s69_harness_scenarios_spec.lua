-- S69 S4: the three in-TTS reload scenarios for activation-scoped spell
-- effects (lua/test_harness.lua, s69r.*), run headless so a mutation of the
-- record / rehydrate path turns them red under busted too.
--
-- Same two deliberate differences from the live VM as
-- spec/s68_harness_scenarios_spec.lua:
--   * JSON: the mock's encode turns every table into "{}", so a strict,
--     deep-copying stand-in is installed for the run -- in TTS the scenarios
--     go through MoonSharp's real JSON, which is the point of having them in
--     the harness at all.
--   * State._on_pending_decision is nil here (only main.lua's onLoad wires it),
--     so the prompts are raised but not rendered.
-- And one more: no onLoad runs under busted, so Setup._pristine_events (the
-- module-load bus the scenarios' reload restores -- it carries Spells'
-- activation-end cleanup) is captured here the way onLoad captures it.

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

-- What onLoad's Setup.capture_pristine_events() would hold: the handler set
-- registered at module load.
local MODULE_LOAD_EVENTS = Events.snapshot()

local NAMES = { "s69r.forced_march_buff", "s69r.diehard_floor", "s69r.soul_tethering_expires" }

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
        local key = "S69S4JSON#" .. n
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

describe("S69 S4: the s69r.* harness scenarios run headless", function()
    local pristine0

    before_each(function()
        pristine0 = Setup._pristine_events
        Setup._pristine_events = MODULE_LOAD_EVENTS
        install_json()
    end)

    after_each(function()
        Setup._pristine_events = pristine0
    end)

    for _, name in ipairs(NAMES) do
        it(name, function()
            assert.is_not_nil(TestRunner._tests[name], "registered")
            local res = TestRunner.run(name)
            local row = res.results[1]
            assert.is_nil(row.error, tostring(row.error))
            assert.is_true(#(row.assertions or {}) > 10, "the body ran its assertions")
            assert.is_true(row.passed, failed_labels(row))
            assert.is_nil(Flow._record, "the live record is put back (nil)")
            assert.is_nil(State.pending_decision, "the harness left nothing pending")
        end)

        -- The live game's own VM-only list, Flow record, spell drop and Soul
        -- Tethering's physical discard must neither leak INTO the sandbox nor
        -- be lost: each is cleared (or stubbed) for the body and given back by
        -- identity.
        it(name .. " -- the live VM list, record, drop and discard mirror are isolated and given back", function()
            local discard0, release0 = Bridge.discard_hand_card_by_name, Bridge.release_spell_drop
            local live_fx = { "live_fx_sid" }
            local live_record = { v = 1, pending = { type = "overwatch", class = "B", player_key = "player2" } }
            local live_drop = { guid = "live_card", player_key = "player1", card_name = "Shatter" }
            Spells._activation_effects = live_fx
            Flow._record = live_record
            Bridge._pending_spell_drop = live_drop
            local physical = 0
            local real_discard = function()
                physical = physical + 1
                return true
            end
            Bridge.discard_hand_card_by_name = real_discard
            Bridge.release_spell_drop = function()
                physical = physical + 1
            end
            local row = TestRunner.run(name).results[1]
            local discard_after = Bridge.discard_hand_card_by_name
            Bridge.discard_hand_card_by_name, Bridge.release_spell_drop = discard0, release0
            local fx_after, record_after, drop_after =
                Spells._activation_effects, Flow._record, Bridge._pending_spell_drop
            Spells._activation_effects, Flow._record, Bridge._pending_spell_drop = {}, nil, nil
            assert.is_true(row.passed, tostring(row.error) .. " " .. failed_labels(row))
            assert.are.equal(live_fx, fx_after, "the live VM list is given back")
            assert.are.same({ "live_fx_sid" }, live_fx, "...untouched")
            assert.are.equal(live_record, record_after, "the live record is given back")
            assert.are.equal(live_drop, drop_after, "the live spell drop is given back")
            assert.are.equal(real_discard, discard_after, "the discard mirror is put back")
            assert.are.equal(0, physical, "no physical card moved")
        end)
    end

    -- With no onLoad bus to restore, the reload could not carry the
    -- activation-end cleanup; the scenarios refuse with a named PRECONDITION
    -- rather than failing later on a confusing teardown assertion.
    it("with no captured module-load bus the scenarios fail on their PRECONDITION", function()
        Setup._pristine_events = nil
        local row = TestRunner.run("s69r.forced_march_buff").results[1]
        assert.is_false(row.passed)
        assert.matches("onLoad captured the module%-load bus", failed_labels(row))
    end)
end)
