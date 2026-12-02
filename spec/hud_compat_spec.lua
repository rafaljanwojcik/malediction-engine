-- Tests for lua/hud_compat.lua
require("spec.tts_mock")
require("config")
require("state")
-- The marker's whole naming argument is "Bridge.clear_unit_buttons must not
-- sweep it". Asserting that against a hand-copied list of names proves nothing,
-- so the real module is loaded and the guard runs against production code.
-- `events` is bridge.lua's only hard load-time dependency (it calls
-- Bridge.register_event_handlers at file scope); the list is kept at that
-- minimum on purpose, because `require` memoises for the whole busted run and
-- a spec file that drags in extra modules changes which existence-gated
-- registrations later files see (spec/test_harness_spec.lua:14-23).
require("events")
require("bridge")
require("lua.hud_compat")

local function make_mock_obj()
    local calls = {}
    local obj = {
        call = function(fn_name, params)
            table.insert(calls, { fn = fn_name, params = params })
        end,
    }
    return obj, calls
end

---A fake standee with a faithful TTS button table.
---
---Two details are load-bearing and a laxer mock would hide the bug they exist
---to catch:
---  * buttons are indexed from 0, and removeButton RENUMBERS every survivor
---    after the removed one. That is what makes ascending removal skip
---    entries.
---  * getButtons returns a fresh table of fresh entries — a snapshot. Real TTS
---    copies the index values out, so a caller iterating the snapshot is
---    holding indices that go stale as it removes. Returning live references
---    instead would silently "fix" ascending removal in the mock only.
---@param overrides table|nil Fields to replace on the object (e.g. a throwing
---  createButton)
---@param omit string[]|nil Method names to DELETE, modelling the stale
---  userdata wrapper that is truthy but whose method fields come back nil.
---  This cannot be expressed through `overrides`: `pairs{ getButtons = nil }`
---  yields nothing, so an override of nil silently leaves the method in place
---  and the test passes without ever exercising the guard.
---@return table obj, table buttons Live button list, newest last
local function make_standee(overrides, omit)
    local buttons = {}
    local obj = {
        call = function() end,
        createButton = function(params)
            table.insert(buttons, {
                click_function = params.click_function,
                label = params.label,
                position = params.position,
                width = params.width,
                height = params.height,
                font_size = params.font_size,
                index = #buttons, -- TTS indexes buttons from 0
            })
        end,
        getButtons = function()
            local snapshot = {}
            for i, b in ipairs(buttons) do
                snapshot[i] = {
                    click_function = b.click_function,
                    label = b.label,
                    index = b.index,
                }
            end
            return snapshot
        end,
        removeButton = function(index)
            for i, b in ipairs(buttons) do
                if b.index == index then
                    table.remove(buttons, i)
                    break
                end
            end
            for i, b in ipairs(buttons) do
                b.index = i - 1
            end
        end,
    }
    for k, v in pairs(overrides or {}) do
        obj[k] = v
    end
    for _, name in ipairs(omit or {}) do
        obj[name] = nil
    end
    return obj, buttons
end

---Count the markers this module painted on a mock standee's button list.
---@param buttons table
---@return integer
local function count_markers(buttons)
    local n = 0
    for _, b in ipairs(buttons) do
        if b.click_function == HudCompat.ACTIVATED_LABEL_CLICK_FN then
            n = n + 1
        end
    end
    return n
end

-- Test isolation. busted insulates spec FILES from one another but not the
-- individual tests inside a file, and every engine module is a mutable _G
-- table. Without these two hooks a stub left on Combat/Bridge/State/... by one
-- test survives into every later test in this file, and `busted
-- --shuffle-tests` goes red on most seeds. Contract: spec/tts_mock.lua.
before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("HudCompat", function()
    it("modify_health calls ModifyHealth with amount", function()
        local obj, calls = make_mock_obj()
        HudCompat.modify_health(obj, -3)
        assert.are.equal(1, #calls)
        assert.are.equal("ModifyHealth", calls[1].fn)
        assert.are.equal(-3, calls[1].params.amount)
    end)

    it("modify_max_health calls ModifyMaxHealth with amount", function()
        local obj, calls = make_mock_obj()
        HudCompat.modify_max_health(obj, 5)
        assert.are.equal(1, #calls)
        assert.are.equal("ModifyMaxHealth", calls[1].fn)
        assert.are.equal(5, calls[1].params.amount)
    end)

    it("set_initial_state calls SetInitialState with state table", function()
        local obj, calls = make_mock_obj()
        local state = { health = { current = 10, max = 10 } }
        HudCompat.set_initial_state(obj, state)
        assert.are.equal(1, #calls)
        assert.are.equal("SetInitialState", calls[1].fn)
        assert.are.equal(10, calls[1].params.health.current)
    end)

    it("modify_condition calls ModifyCondition with name and amount", function()
        local obj, calls = make_mock_obj()
        HudCompat.modify_condition(obj, "Aura", 2)
        assert.are.equal(1, #calls)
        assert.are.equal("ModifyCondition", calls[1].fn)
        assert.are.equal("Aura", calls[1].params.name)
        assert.are.equal(2, calls[1].params.amount)
    end)

    it("modify_aura calls ModifyAura with amount", function()
        local obj, calls = make_mock_obj()
        HudCompat.modify_aura(obj, 3)
        assert.are.equal(1, #calls)
        assert.are.equal("ModifyAura", calls[1].fn)
        assert.are.equal(3, calls[1].params.amount)
    end)

    it("modify_move_range calls ModifyMoveRange with amount", function()
        local obj, calls = make_mock_obj()
        HudCompat.modify_move_range(obj, -2)
        assert.are.equal(1, #calls)
        assert.are.equal("ModifyMoveRange", calls[1].fn)
        assert.are.equal(-2, calls[1].params.amount)
    end)

    -- =========================================================
    -- set_activated: asserted against a fake that reproduces the REAL
    -- RSS_Model ModifyCondition semantics (verified verbatim against the
    -- live Workshop model script, 2026-08-03):
    --     amount == 0            -> toggle: v = max(0, 1 - v)   (0 -> 1 !)
    --     amount ~= 0, no loop   -> v = max(0, v + amount)
    --     then for "Activated":  v ~= 1 -> v = 0
    -- Asserting the call *shape* (name/amount) instead of the resulting
    -- condition value is what let the toggle/overflow bugs live: both
    -- `amount = 0` and `amount = 1` look correct in isolation.
    -- =========================================================

    ---A fake per-model script implementing the live ModifyCondition contract.
    ---@param initial integer Starting value of the Activated condition
    local function make_model(initial)
        local m = { Activated = initial or 0, Aura = 0 }
        local obj = {
            call = function(fn_name, params)
                if fn_name ~= "ModifyCondition" then
                    return
                end
                local name = params.name
                if params.amount == 0 then
                    m[name] = math.max(0, 1 - (m[name] or 0))
                else
                    m[name] = math.max(0, (m[name] or 0) + params.amount)
                end
                if name == "Activated" and m.Activated ~= 1 then
                    m.Activated = 0
                end
            end,
        }
        return obj, m
    end

    it("set_activated true activates a clear model", function()
        local obj, model = make_model(0)
        HudCompat.set_activated(obj, true)
        assert.are.equal(1, model.Activated)
    end)

    it("set_activated false clears an activated model", function()
        local obj, model = make_model(1)
        HudCompat.set_activated(obj, false)
        assert.are.equal(0, model.Activated)
    end)

    it("set_activated false leaves an already-clear model clear", function()
        -- amount = 0 hits the model's TOGGLE branch, which turns a clear
        -- model ON. Every "unexhaust" on a already-refreshed standee would
        -- otherwise light the flag and wash the base colour out.
        local obj, model = make_model(0)
        HudCompat.set_activated(obj, false)
        assert.are.equal(0, model.Activated)
    end)

    it("set_activated true keeps an already-activated model activated", function()
        -- amount = 1 on a model already at 1 overflows to 2, and the model's
        -- Activated branch forces anything that isn't exactly 1 back to 0 —
        -- rendering NOT activated while the engine believes it is exhausted.
        local obj, model = make_model(1)
        HudCompat.set_activated(obj, true)
        assert.are.equal(1, model.Activated)
    end)

    it("set_activated is idempotent in both directions", function()
        local obj, model = make_model(0)
        for _ = 1, 3 do
            HudCompat.set_activated(obj, true)
            assert.are.equal(1, model.Activated)
        end
        for _ = 1, 3 do
            HudCompat.set_activated(obj, false)
            assert.are.equal(0, model.Activated)
        end
    end)

    it("set_activated never sends amount 0 (the model's toggle branch)", function()
        local obj, calls = make_mock_obj()
        HudCompat.set_activated(obj, true)
        HudCompat.set_activated(obj, false)
        for _, c in ipairs(calls) do
            assert.are.equal("ModifyCondition", c.fn)
            assert.are.equal("Activated", c.params.name)
            assert.is_true(c.params.amount ~= 0, "amount 0 is the model's toggle branch")
        end
    end)

    -- =========================================================
    -- reset_health: floor-then-restore pattern
    -- The per-model script exposes only ModifyHealth (delta). Reset to max
    -- requires clamping down first, then adding max — otherwise the +max
    -- delta could push current above max (ModifyHealth has no upper clamp).
    -- =========================================================

    it("reset_health issues two ModifyHealth calls: floor then restore", function()
        local obj, calls = make_mock_obj()
        HudCompat.reset_health(obj, 12)
        assert.are.equal(2, #calls)
        assert.are.equal("ModifyHealth", calls[1].fn)
        assert.are.equal("ModifyHealth", calls[2].fn)
    end)

    it("reset_health floors first with a large negative delta", function()
        local obj, calls = make_mock_obj()
        HudCompat.reset_health(obj, 12)
        -- Delta must be large enough to drive current to 0 regardless of
        -- its pre-reset value. A small negative (e.g. -12) would only
        -- reach 0 if current was ≤ 12; higher values would leave residue.
        assert.is_true(calls[1].params.amount <= -9999, "floor delta must be ≤ -9999")
    end)

    it("reset_health restores exactly max_health after the floor", function()
        local obj, calls = make_mock_obj()
        HudCompat.reset_health(obj, 7)
        assert.are.equal(7, calls[2].params.amount)
    end)

    it("reset_health works for any positive max (idempotent shape)", function()
        for _, max in ipairs({ 1, 5, 12, 18, 99 }) do
            local obj, calls = make_mock_obj()
            HudCompat.reset_health(obj, max)
            assert.are.equal(2, #calls)
            assert.is_true(calls[1].params.amount < 0)
            assert.are.equal(max, calls[2].params.amount)
        end
    end)

    -- =========================================================
    -- Engine-painted "ACTIVATED" marker.
    -- 394 of the mod's 468 standee scripts no longer render the model-side
    -- Activated icon in the full-HUD path the engine drives, so the engine
    -- paints its own label with obj.createButton. set_activated is the single
    -- funnel (~13 call sites), which means these tests cover all of them.
    -- =========================================================

    describe("activated marker", function()
        it("paints exactly one marker when activated", function()
            local obj, buttons = make_standee()
            HudCompat.set_activated(obj, true)
            assert.are.equal(1, count_markers(buttons))
            assert.are.equal("ACTIVATED", buttons[1].label)
        end)

        it("painting twice leaves exactly one marker, not two", function()
            -- The createButton mirror of the ModifyCondition overflow trap.
            -- set_activated(true) fires repeatedly on the same standee —
            -- Actions.begin_activation, then any reactive exhaust, then a
            -- resync — and createButton has no idempotency of its own, so
            -- without the pre-paint sweep the labels stack up.
            local obj, buttons = make_standee()
            for _ = 1, 4 do
                HudCompat.set_activated(obj, true)
            end
            assert.are.equal(1, count_markers(buttons))
        end)

        it("removes the marker when deactivated", function()
            local obj, buttons = make_standee()
            HudCompat.set_activated(obj, true)
            HudCompat.set_activated(obj, false)
            assert.are.equal(0, count_markers(buttons))
        end)

        it("clearing on an already-clear standee stays clear", function()
            -- Phases._do_refresh clears every unit every round, whether or not
            -- it was exhausted.
            local obj, buttons = make_standee()
            HudCompat.set_activated(obj, false)
            HudCompat.set_activated(obj, false)
            assert.are.equal(0, count_markers(buttons))
        end)

        it("removes EVERY stacked marker and leaves other buttons alone", function()
            -- The descending-order requirement, made observable. removeButton
            -- renumbers the survivors, so an ascending loop over the snapshot
            -- removes index 0, then asks for index 1 — which is now a
            -- different button — and finally for an index that no longer
            -- exists, stranding a marker on the model.
            local obj, buttons = make_standee()
            for _ = 1, 3 do
                obj.createButton({ click_function = HudCompat.ACTIVATED_LABEL_CLICK_FN, label = "ACTIVATED" })
            end
            obj.createButton({ click_function = "onUnitTargetClick", label = "Target" })

            HudCompat.set_activated(obj, false)

            assert.are.equal(0, count_markers(buttons))
            assert.are.equal(1, #buttons)
            assert.are.equal("onUnitTargetClick", buttons[1].click_function)
        end)

        it("never removes buttons that belong to another owner", function()
            local obj, buttons = make_standee()
            obj.createButton({ click_function = "onUnitActivateClick", label = "Activate" })
            HudCompat.set_activated(obj, true)
            HudCompat.set_activated(obj, false)
            assert.are.equal(1, #buttons)
            assert.are.equal("onUnitActivateClick", buttons[1].click_function)
        end)

        it("Bridge.clear_unit_buttons sweeps the Activate plate but leaves the marker standing", function()
            -- bridge.lua:4893-4897 removes five click_functions BY NAME, and it
            -- runs on every target/activate re-paint — several times per turn,
            -- on standees that are also wearing the marker.
            --
            -- Driven through the real Bridge.clear_unit_buttons rather than
            -- against a mirrored copy of that name list: the failure worth
            -- catching is somebody WIDENING the sweep (adding the marker's name,
            -- or dropping the name filter and clearing every button), and a spec
            -- that only compares constants the spec itself declares can never go
            -- red for that. This one does.
            local obj, buttons = make_standee()
            _G.getObjectFromGUID = function()
                return obj
            end
            Bridge._unit_buttons = { { guid = "g_marked", unit_id = "u_marked", btn_type = "activate" } }
            obj.createButton({ click_function = "onUnitActivateClick", label = "Activate" })
            HudCompat.set_activated(obj, true)
            assert.are.equal(2, #buttons, "precondition: an Activate plate AND a marker are both on the model")

            Bridge.clear_unit_buttons()

            assert.are.equal(1, #buttons)
            assert.are.equal(
                HudCompat.ACTIVATED_LABEL_CLICK_FN,
                buttons[1].click_function,
                "the marker must outlive ordinary unit-button teardown"
            )
        end)

        it("a standee whose createButton throws neither propagates nor blocks ModifyCondition", function()
            -- set_activated runs inside continuation drains and decision
            -- callbacks; a HUD fault there must not abort the game action.
            local calls = {}
            local obj = make_standee({
                createButton = function()
                    error("stale userdata")
                end,
                call = function(fn_name, params)
                    table.insert(calls, { fn = fn_name, params = params })
                end,
            })

            assert.has_no.errors(function()
                HudCompat.set_activated(obj, true)
            end)

            assert.are.equal(2, #calls)
            assert.are.equal(-99, calls[1].params.amount)
            assert.are.equal(1, calls[2].params.amount)
        end)

        -- The MIRROR of the test above, and the half the paint-before-obj.call
        -- ordering in set_activated actually exists for. The createButton case
        -- proves a HUD fault cannot cost us the mod-side flag; these two prove
        -- the converse — a throwing obj.call cannot cost us the marker, because
        -- the paint has already completed by the time the first ModifyCondition
        -- is issued.
        --
        -- Without them the ordering claim is uncovered: moving
        -- `_paint_activated_label` below the two obj.call lines leaves the whole
        -- rest of this file green while destroying exactly that invariant.
        --
        -- pcall'd rather than assert.has_error on purpose: the ModifyCondition
        -- pair is bare TODAY, so the throw escapes, but the claim under test is
        -- about the MARKER, not about whether the pair is guarded. Adding a
        -- guard there later must not turn these red.

        it("a standee whose obj.call throws still ends up with exactly one marker", function()
            local obj, buttons = make_standee({
                call = function()
                    error("stale userdata: CLR NRE on ModifyCondition")
                end,
            })

            pcall(HudCompat.set_activated, obj, true)

            assert.are.equal(1, count_markers(buttons), "the marker must be painted before the first obj.call")
        end)

        it("a standee whose obj.call throws still ends up with NO marker when clearing", function()
            -- Same ordering, opposite direction, and the one that actually bites:
            -- a stale ACTIVATED plate left on a refreshed unit tells the player
            -- it cannot act when it can.
            local obj, buttons = make_standee()
            HudCompat.set_activated(obj, true)
            assert.are.equal(1, count_markers(buttons), "precondition: the marker is on the model")
            obj.call = function()
                error("stale userdata: CLR NRE on ModifyCondition")
            end

            pcall(HudCompat.set_activated, obj, false)

            assert.are.equal(0, count_markers(buttons), "the sweep must complete before the first obj.call")
        end)

        it("a throwing obj.call does not propagate out of set_activated (guarded terminal, G1)", function()
            -- The two specs above deliberately pcall the call so that adding a
            -- guard could not turn them red for the wrong reason. THIS one
            -- asserts the guard itself: 10 of the 14 set_activated call sites
            -- are bare, and the bare ones are the dangerous ones --
            -- combat.lua's process_defeat (async, inside a continuations
            -- drain), templates.lua's Persist / Distract callbacks, and
            -- phases.lua's round refresh, where one dead wrapper would stop
            -- every LATER unit from being refreshed. Losing the visual beats
            -- freezing the turn.
            local obj, buttons = make_standee({
                call = function()
                    error("stale userdata: CLR NRE on ModifyCondition")
                end,
            })

            assert.has_no.errors(function()
                HudCompat.set_activated(obj, true)
            end)
            -- and the half that CAN still succeed did
            assert.are.equal(1, count_markers(buttons), "the marker must survive a faulting obj.call")
        end)

        it("a standee missing getButtons entirely is handled", function()
            -- A stale wrapper is truthy but hands back nil method fields, so
            -- the sweep must NIL-check before calling. Painting is the
            -- discriminator: without the check, obj.getButtons() raises, the
            -- pcall swallows it, and the marker silently never appears —
            -- "no error" alone would pass either way.
            local calls = {}
            local obj, buttons = make_standee({
                call = function(fn_name, params)
                    table.insert(calls, { fn = fn_name, params = params })
                end,
            }, { "getButtons" })
            assert.is_nil(obj.getButtons, "the stale-wrapper mock must actually be missing the method")

            assert.has_no.errors(function()
                HudCompat.set_activated(obj, true)
            end)
            assert.are.equal(2, #calls)
            assert.are.equal(1, count_markers(buttons))
        end)

        it("a standee missing removeButton is handled", function()
            -- Same shape: bail out of the sweep rather than call a nil field,
            -- so the paint below it still runs.
            local obj, buttons = make_standee(nil, { "removeButton" })
            assert.is_nil(obj.removeButton, "the stale-wrapper mock must actually be missing the method")
            -- Seed a marker so the sweep has something to try to remove: with
            -- removeButton present the loop would call it, so this is the case
            -- the guard exists for.
            obj.createButton({ click_function = HudCompat.ACTIVATED_LABEL_CLICK_FN, label = "ACTIVATED" })

            assert.has_no.errors(function()
                HudCompat.set_activated(obj, true)
            end)
            assert.are.equal(2, count_markers(buttons), "cannot remove without removeButton, but must still paint")
        end)

        it("_paint_activated_label reports the fault instead of raising", function()
            local obj = make_standee({
                getButtons = function()
                    error("dead wrapper")
                end,
            })
            assert.is_false(HudCompat._paint_activated_label(obj, true))
            assert.is_true(HudCompat._paint_activated_label(make_standee(), true))
        end)

        it("leaves the ModifyCondition -99/+1 sequence exactly as it was", function()
            -- Pin, not a restatement: the marker work was added to this same
            -- function, and the mod-side flag is the only exhaust signal the
            -- other 74 standee scripts still render. A future edit here must
            -- not change the delta sequence.
            local calls = {}
            local obj = make_standee({
                call = function(fn_name, params)
                    table.insert(calls, { fn = fn_name, params = params })
                end,
            })

            HudCompat.set_activated(obj, true)
            assert.are.equal(2, #calls)
            assert.are.equal("ModifyCondition", calls[1].fn)
            assert.are.equal("Activated", calls[1].params.name)
            assert.are.equal(-99, calls[1].params.amount)
            assert.are.equal("ModifyCondition", calls[2].fn)
            assert.are.equal("Activated", calls[2].params.name)
            assert.are.equal(1, calls[2].params.amount)

            calls = {}
            HudCompat.set_activated(obj, false)
            assert.are.equal(1, #calls)
            assert.are.equal("ModifyCondition", calls[1].fn)
            assert.are.equal("Activated", calls[1].params.name)
            assert.are.equal(-99, calls[1].params.amount)
        end)
    end)

    describe("resync_activated_labels", function()
        it("repaints an exhausted unit's marker and clears a ready unit's", function()
            State.init()
            local ex_obj, ex_buttons = make_standee()
            local ready_obj, ready_buttons = make_standee()
            -- The ready unit carries a stale marker: it was exhausted when the
            -- save was written, the refresh cleared its flag, and nothing on
            -- the load path re-painted the model.
            ready_obj.createButton({ click_function = HudCompat.ACTIVATED_LABEL_CLICK_FN, label = "ACTIVATED" })
            State.add_test_unit({ unit_id = "u_ex", guid = "g_ex", exhausted = true })
            State.add_test_unit({ unit_id = "u_ready", guid = "g_ready", exhausted = false })
            local by_guid = { g_ex = ex_obj, g_ready = ready_obj }
            _G.getObjectFromGUID = function(guid)
                return by_guid[guid]
            end

            local count = HudCompat.resync_activated_labels()

            assert.are.equal(2, count)
            assert.are.equal(1, count_markers(ex_buttons))
            assert.are.equal(0, count_markers(ready_buttons))
        end)

        it("one dead standee does not stop the rest of the board re-syncing", function()
            State.init()
            local live_obj, live_buttons = make_standee()
            local dead_obj = make_standee({
                call = function()
                    error("stale userdata")
                end,
            })
            State.add_test_unit({ unit_id = "u_dead", guid = "g_dead", exhausted = true })
            State.add_test_unit({ unit_id = "u_live", guid = "g_live", exhausted = true })
            local by_guid = { g_dead = dead_obj, g_live = live_obj }
            _G.getObjectFromGUID = function(guid)
                return by_guid[guid]
            end

            local count = HudCompat.resync_activated_labels()

            assert.are.equal(1, count, "only the live standee counts as re-asserted")
            assert.are.equal(1, count_markers(live_buttons))
        end)

        it("skips units whose GUID resolves to nothing", function()
            State.init()
            State.add_test_unit({ unit_id = "u_logical", guid = "not_a_real_guid", exhausted = true })
            _G.getObjectFromGUID = function()
                return nil
            end
            assert.are.equal(0, HudCompat.resync_activated_labels())
        end)
    end)

    -- =========================================================
    -- read_health / set_health: the model's HP bar as an ABSOLUTE.
    --
    -- Every other health call in this module is a DELTA, and nothing in the
    -- engine has ever written the model an absolute value or read one back.
    -- That is what makes a lost push permanent: modify_health(obj, -4) is
    -- fire-and-forget, so a standee that missed one delta (a GUID that did
    -- not resolve at that instant, a player clicking the mod's own HP-bar
    -- onClick handler -- ModIntegrity check 2 -- an unpatched
    -- ModifyMaxHealth double-bump -- check 1) stays wrong for the rest of
    -- the game with no trace at all.
    --
    -- onSave is the read. It is a file-scope global in the model script
    -- closing over its own state table, so obj.call("onSave") hands back
    -- that model's JSON synchronously -- unlike UI.getAttribute, which lags
    -- a frame (feedback_tts_ui_getattribute_lag). See this file's header.
    -- =========================================================

    ---A JSON stand-in that round-trips real tables.
    ---
    ---spec/tts_mock.lua's JSON.encode returns "{}" for every table and
    ---JSON.decode returns an EMPTY table for every string, so a spec built on
    ---it would pass against code that read the wrong field, or no field at
    ---all. This models the CONTRACT the engine depends on -- encode yields a
    ---string, decode of that string yields the same table -- without
    ---pretending to test TTS's own serializer.
    local function install_json_passthrough()
        local store = {}
        local n = 0
        _G.JSON = {
            encode = function(value)
                n = n + 1
                local key = "json#" .. n
                store[key] = value
                return key
            end,
            decode = function(str)
                if type(str) ~= "string" then
                    return nil
                end
                return store[str]
            end,
        }
    end

    ---A STATEFUL fake of the RSS_Model script's health half.
    ---
    ---Asserting on a call log alone cannot catch the bug this API exists for:
    ---a sequence of individually plausible deltas that lands on the wrong
    ---number. So this mock runs the model's real arithmetic and the tests
    ---assert the value the bar ENDS on.
    ---
    ---`variant` selects which of the two shipped ModifyMaxHealth bodies runs:
    ---  * "patched"   -- max only (what scripts/fix_max_health_bump.py leaves)
    ---  * "unpatched" -- ALSO bumps current by the same amount. 390 of the
    ---    mod's 468 standee scripts ship this way (ModIntegrity check 1), so
    ---    a max correction silently drags current with it on most models.
    ---Both floor at 0; neither clamps current at max (ModifyHealth has no
    ---upper bound -- the whole reason reset_health floors before restoring).
    ---@param current integer
    ---@param max integer
    ---@param variant string|nil "patched" (default) or "unpatched"
    local function make_health_model(current, max, variant)
        local m = { current = current, max = max, calls = {} }
        m.obj = {
            call = function(fn, params)
                table.insert(m.calls, { fn = fn, params = params })
                if fn == "onSave" then
                    return JSON.encode({ state = { health = { current = m.current, max = m.max } } })
                elseif fn == "ModifyHealth" then
                    m.current = math.max(0, m.current + params.amount)
                elseif fn == "ModifyMaxHealth" then
                    m.max = math.max(0, m.max + params.amount)
                    if variant == "unpatched" then
                        m.current = math.max(0, m.current + params.amount)
                    end
                end
            end,
        }
        return m
    end

    ---Make a stateful model unreadable while leaving its writes working --
    ---the scriptless-object / older-variant case the blind path exists for.
    ---@param m table from make_model
    local function blind(m)
        local inner = m.obj.call
        m.obj.call = function(fn, params)
            if fn == "onSave" then
                return nil
            end
            return inner(fn, params)
        end
        return m
    end

    ---Count calls to one model function in a stateful mock's log.
    local function count_calls(m, fn)
        local n = 0
        for _, c in ipairs(m.calls) do
            if c.fn == fn then
                n = n + 1
            end
        end
        return n
    end

    describe("read_health", function()
        before_each(function()
            install_json_passthrough()
        end)

        it("reads the model's own current and max out of onSave", function()
            local m = make_health_model(7, 18)
            local current, max = HudCompat.read_health(m.obj)
            assert.are.equal(7, current)
            assert.are.equal(18, max)
        end)

        it("returns nil when the object's onSave hands back nothing", function()
            -- A Card, a husk, a terrain prop: any object the engine mistook
            -- for a standee. obj.call on a scriptless object yields no value
            -- at all, which MoonSharp reports as void rather than nil --
            -- captured with {f()} for exactly that reason
            -- (feedback_moonsharp_zero_return_void).
            local obj = {
                call = function() end,
            }
            assert.is_nil(HudCompat.read_health(obj))
        end)

        it("returns nil when onSave throws", function()
            local obj = {
                call = function()
                    error("stale userdata")
                end,
            }
            assert.is_nil(HudCompat.read_health(obj))
        end)

        it("returns nil when the decoded save carries no health block", function()
            local obj = {
                call = function()
                    return JSON.encode({ state = { conditions = { Activated = 0 } } })
                end,
            }
            assert.is_nil(HudCompat.read_health(obj))
        end)
    end)

    describe("set_health", function()
        before_each(function()
            install_json_passthrough()
        end)

        it("converges a drifted bar onto the engine's exact values", function()
            -- The reported symptom's shape: engine says 14/18, the bar still
            -- says 18/18 because a delta never landed.
            local m = make_health_model(18, 18)
            assert.is_true(HudCompat.set_health(m.obj, 14, 18))
            assert.are.equal(14, m.current)
            assert.are.equal(18, m.max)
        end)

        it("writes the exact delta, not a floor-and-restore, when it can read", function()
            local m = make_health_model(18, 18)
            HudCompat.set_health(m.obj, 14, 18)
            local health = {}
            for _, c in ipairs(m.calls) do
                if c.fn == "ModifyHealth" then
                    table.insert(health, c.params.amount)
                end
            end
            assert.are.equal(1, #health, "a readable model needs one corrective delta, not a reset pair")
            assert.are.equal(-4, health[1])
        end)

        it("writes NOTHING when the model already agrees", function()
            -- Idempotence is what lets this run at every bind point and in a
            -- board-wide resync without flickering the bar to 0 and back.
            local m = make_health_model(14, 18)
            assert.is_true(HudCompat.set_health(m.obj, 14, 18))
            assert.are.equal(0, count_calls(m, "ModifyHealth"))
            assert.are.equal(0, count_calls(m, "ModifyMaxHealth"))
            assert.are.equal(14, m.current)
            assert.are.equal(18, m.max)
        end)

        it("corrects max as well as current -- the wrong-model claim case", function()
            -- A claimed standee may be some other card's model: right name,
            -- wrong statline, or a previous occupant's leftovers.
            local m = make_health_model(12, 12)
            assert.is_true(HudCompat.set_health(m.obj, 9, 9))
            assert.are.equal(9, m.current)
            assert.are.equal(9, m.max)
        end)

        it("lands exactly on target on an UNPATCHED script, whose max write drags current", function()
            -- 390 of 468 standees: ModifyMaxHealth(+6) also does current+6.
            -- A fix that computed both deltas from ONE read would overshoot
            -- current by exactly the max delta and leave the bar at 20/18.
            local m = make_health_model(12, 12, "unpatched")
            assert.is_true(HudCompat.set_health(m.obj, 14, 18))
            assert.are.equal(14, m.current, "the current correction must be computed AFTER the max write")
            assert.are.equal(18, m.max)
        end)

        it("lands exactly on target on a PATCHED script too", function()
            local m = make_health_model(12, 12, "patched")
            assert.is_true(HudCompat.set_health(m.obj, 14, 18))
            assert.are.equal(14, m.current)
            assert.are.equal(18, m.max)
        end)

        it("still lands exactly on target when the model cannot be read", function()
            -- No read means no deltas can be computed, so fall back to the
            -- absolute idiom reset_health already proves live: floor at 0
            -- (clamped, so any starting value works) then add the target.
            local m = blind(make_health_model(3, 9, "unpatched"))
            assert.is_true(HudCompat.set_health(m.obj, 14, 18))
            assert.are.equal(14, m.current)
            assert.are.equal(18, m.max)
        end)

        it("floors before restoring on the blind path -- order is the whole trick", function()
            -- Max pair first: on an unpatched script the max write moves
            -- current, so the current pair has to be the one that lands.
            local m = blind(make_health_model(3, 9))
            HudCompat.set_health(m.obj, 14, 18)

            local seq = {}
            for _, c in ipairs(m.calls) do
                if c.fn ~= "onSave" then
                    table.insert(seq, c.fn .. ":" .. tostring(c.params.amount))
                end
            end
            assert.are.same({
                "ModifyMaxHealth:-9999",
                "ModifyMaxHealth:18",
                "ModifyHealth:-9999",
                "ModifyHealth:14",
            }, seq)
        end)

        it("never raises when the model's writes throw", function()
            -- Called from bind points that sit inside decision callbacks and
            -- continuation drains; a throw there aborts a game action.
            local obj = {
                call = function(fn)
                    if fn == "onSave" then
                        return nil
                    end
                    error("stale userdata")
                end,
            }
            local ok, result = pcall(HudCompat.set_health, obj, 5, 10)
            assert.is_true(ok, "set_health must swallow TTS faults, not propagate them")
            assert.is_false(result)
        end)

        it("refuses nil values instead of writing garbage into the model", function()
            -- The failure mode this guard exists for: a caller reads
            -- unit.max_health off a table that has not been populated yet and
            -- hands through nil. Without the type check the model receives
            -- math.max(0, nil) -- a throw inside the pcall, i.e. a bar left
            -- silently untouched and an ok=true that lies about it.
            local m = make_health_model(14, 18)
            local ok, changed = HudCompat.set_health(m.obj, nil, 18)
            assert.is_false(ok)
            assert.is_false(changed)
            assert.are.equal(0, count_calls(m, "ModifyHealth"))
            assert.are.equal(0, count_calls(m, "ModifyMaxHealth"))
            assert.are.equal(0, count_calls(m, "onSave"), "a rejected call must not even probe the model")

            assert.is_false(HudCompat.set_health(m.obj, 14, nil))
            assert.are.equal(14, m.current, "the bar must be exactly as it was")
            assert.are.equal(18, m.max)
        end)

        it("is a no-op on a nil object", function()
            assert.is_false(HudCompat.set_health(nil, 5, 10))
        end)
    end)

    describe("resync_health", function()
        before_each(function()
            install_json_passthrough()
            State.init()
        end)

        it("converges every unit's bar onto State and reports what had drifted", function()
            local drifted = make_health_model(18, 18)
            local agreed = make_health_model(9, 9)
            State.add_test_unit({ unit_id = "u_drift", guid = "g_drift", health = 14, max_health = 18 })
            State.add_test_unit({ unit_id = "u_ok", guid = "g_ok", health = 9, max_health = 9 })
            local by_guid = { g_drift = drifted.obj, g_ok = agreed.obj }
            _G.getObjectFromGUID = function(guid)
                return by_guid[guid]
            end

            local synced, drift_count, unresolved = HudCompat.resync_health()

            assert.are.equal(14, drifted.current, "the drifted bar must end on the engine's value")
            assert.are.equal(9, agreed.current)
            assert.are.equal(2, synced)
            assert.are.equal(1, drift_count, "only the bar that actually disagreed counts as drifted")
            assert.are.equal(0, unresolved)
            assert.are.equal(0, count_calls(agreed, "ModifyHealth"), "an agreeing model must not be written")
        end)

        it("counts a unit whose GUID resolves to nothing as unresolved", function()
            -- The silent failure this whole investigation ran into: a unit
            -- carrying a synthetic or stale GUID takes engine damage its
            -- model never hears about, and nothing anywhere says so.
            State.add_test_unit({ unit_id = "u_logical", guid = "guid_u_logical", health = 4, max_health = 10 })
            _G.getObjectFromGUID = function()
                return nil
            end

            local synced, drift_count, unresolved = HudCompat.resync_health()

            assert.are.equal(0, synced)
            assert.are.equal(0, drift_count)
            assert.are.equal(1, unresolved)
        end)

        it("counts a unit bound to a SCRIPTLESS object as unresolved, and writes nothing at it", function()
            -- Not hypothetical, and not rare: Bridge.place_unit binds
            -- `guid = standee_guid or entry.card_guid or ("guid_" .. uid)`, so
            -- a deploy where no standee was dropped leaves unit.guid pointing
            -- at the unit's CARD. A card resolves through getObjectFromGUID
            -- like anything else -- what it cannot do is answer onSave.
            --
            -- The old code took that as "unreadable model" and entered the
            -- BLIND path, which sets changed = true unconditionally. So this
            -- unit was counted synced + drifted on EVERY run, forever, and got
            -- four no-op deltas pushed at an object with no health bar. A
            -- triage run then read "1 bar had drifted and has been repaired"
            -- when the truth was "1 unit has no model at all" -- the diagnostic
            -- inverting the one question it exists to answer.
            --
            -- Stage D's own place_unit gate already refuses to touch a card in
            -- exactly this case; this is the other half of the same item.
            local writes = {}
            local card = {
                call = function(fn, params)
                    if fn ~= "onSave" then
                        table.insert(writes, fn .. ":" .. tostring(params and params.amount))
                    end
                    return nil
                end,
            }
            State.add_test_unit({ unit_id = "u_card", guid = "card_guid_1", health = 14, max_health = 18 })
            _G.getObjectFromGUID = function()
                return card
            end

            local synced, drift_count, unresolved = HudCompat.resync_health()

            assert.are.same({}, writes, "an object with no health bar must not be written at")
            assert.are.equal(0, synced)
            assert.are.equal(0, drift_count, "a bar that was never read cannot be reported as repaired")
            assert.are.equal(1, unresolved, "unreadable means a lost BINDING, which no HUD fix can repair")
        end)

        it("keeps reporting it unresolved on a second run -- it never converges", function()
            -- The blind path's changed = true was not a one-off mis-count: the
            -- probe can never converge an object that has no health to
            -- converge, so the old code reported the same phantom repair on
            -- every single run of the diagnostic.
            local card = {
                call = function()
                    return nil
                end,
            }
            State.add_test_unit({ unit_id = "u_card", guid = "card_guid_1", health = 14, max_health = 18 })
            _G.getObjectFromGUID = function()
                return card
            end

            HudCompat.resync_health()
            local synced, drift_count, unresolved = HudCompat.resync_health()

            assert.are.equal(0, synced)
            assert.are.equal(0, drift_count)
            assert.are.equal(1, unresolved)
        end)

        it("still repairs a readable model that a blind-path unit shares the board with", function()
            -- The gate must cost nothing: one unbound unit may not stop the
            -- units that DO have models from being converged.
            local live = make_health_model(18, 18)
            State.add_test_unit({ unit_id = "u_card", guid = "card_guid_1", health = 14, max_health = 18 })
            State.add_test_unit({ unit_id = "u_live", guid = "g_live", health = 14, max_health = 18 })
            local by_guid = {
                card_guid_1 = {
                    call = function()
                        return nil
                    end,
                },
                g_live = live.obj,
            }
            _G.getObjectFromGUID = function(guid)
                return by_guid[guid]
            end

            local synced, drift_count, unresolved = HudCompat.resync_health()

            assert.are.equal(14, live.current)
            assert.are.equal(1, synced)
            assert.are.equal(1, drift_count)
            assert.are.equal(1, unresolved)
        end)

        it("one dead wrapper does not stop the rest of the board", function()
            local live = make_health_model(18, 18)
            State.add_test_unit({ unit_id = "u_dead", guid = "g_dead", health = 5, max_health = 10 })
            State.add_test_unit({ unit_id = "u_live", guid = "g_live", health = 14, max_health = 18 })
            local by_guid = {
                g_dead = {
                    call = function()
                        error("stale userdata")
                    end,
                },
                g_live = live.obj,
            }
            _G.getObjectFromGUID = function(guid)
                return by_guid[guid]
            end

            local synced = HudCompat.resync_health()

            assert.are.equal(14, live.current)
            assert.are.equal(1, synced)
        end)
    end)
end)
