-- S193 online fixes, stage S1A: the engine-painted activation marker.
--
--   5.1  "<removeButton>: Could not find matching button index" on every
--        End Activation that ends a round. Actions.end_activation clears the
--        marker, then Phases._do_refresh clears it AGAIN in the same frame; the
--        second getButtons still lists the button the first call removed, so
--        the second removeButton names an index that is gone. HudCompat now
--        tracks which standees it has labelled and touches the buttons only
--        when there is something of its own to remove.
--   6.3  The marker read "ACTIVATED" / "already activated this round" on the
--        unit that was still mid-activation. It now reads ACTIVATING while the
--        unit is the current activation.
require("spec.tts_mock")
require("config")
require("state")
require("events")
require("bridge")
require("lua.hud_compat")

---A standee whose button list behaves like TTS within ONE frame: removeButton
---takes the button out at the end of the frame (`flush`), so a getButtons in
---the same frame still lists it, and a second removeButton on that index is
---the logged error the live game printed. The error is LOGGED, not thrown --
---which is why the pcall in _paint_activated_label never hid it.
local function frame_standee(guid)
    local buttons, doomed, errors = {}, {}, {}
    local obj = { call = function() end }
    obj.getGUID = function()
        return guid
    end
    obj.createButton = function(p)
        table.insert(buttons, {
            click_function = p.click_function,
            label = p.label,
            tooltip = p.tooltip,
            index = #buttons,
        })
    end
    obj.getButtons = function()
        local snap = {}
        for i, b in ipairs(buttons) do
            snap[i] = { click_function = b.click_function, label = b.label, tooltip = b.tooltip, index = b.index }
        end
        return snap
    end
    obj.removeButton = function(index)
        if doomed[index] or not buttons[index + 1] then
            table.insert(errors, "<removeButton>: Could not find matching button index")
            return false
        end
        doomed[index] = true
        return true
    end
    local function flush()
        local keep = {}
        for _, b in ipairs(buttons) do
            if not doomed[b.index] then
                table.insert(keep, b)
            end
        end
        for i, b in ipairs(keep) do
            b.index = i - 1
        end
        buttons = keep
        doomed = {}
    end
    local function markers()
        local out = {}
        for _, b in ipairs(buttons) do
            if b.click_function == HudCompat.ACTIVATED_LABEL_CLICK_FN then
                table.insert(out, b)
            end
        end
        return out
    end
    return obj, { errors = errors, flush = flush, markers = markers }
end

describe("S193 S1A: the activation marker", function()
    local saved_getObject

    before_each(function()
        _tts_mock.snapshot()
        State.init()
        HudCompat._labelled = {}
        saved_getObject = _G.getObjectFromGUID
    end)

    after_each(function()
        _G.getObjectFromGUID = saved_getObject -- luacheck: ignore 122
        _tts_mock.restore()
    end)

    describe("5.1 the double clear on a round-ending End Activation", function()
        it("two clears in one frame call removeButton once and log no error", function()
            local obj, f = frame_standee("g1")
            HudCompat.set_activated(obj, true)
            f.flush()
            assert.are.equal(1, #f.markers(), "precondition: the marker is on the model")

            -- Actions.end_activation, then Phases._do_refresh, same frame.
            HudCompat.set_activated(obj, false)
            HudCompat.set_activated(obj, false)
            f.flush()

            assert.are.same({}, f.errors)
            assert.are.equal(0, #f.markers())
        end)

        it("a clear then a paint in one frame logs no error and leaves one marker", function()
            -- The paint must not sweep a standee it has just cleared: the
            -- frame's getButtons still lists the button that clear removed.
            local obj, f = frame_standee("g1")
            HudCompat.set_activated(obj, true)
            f.flush()
            HudCompat.set_activated(obj, false)
            HudCompat.set_activated(obj, true)
            f.flush()
            assert.are.same({}, f.errors)
            assert.are.equal(1, #f.markers())
        end)

        it("a repaint of the same plate touches no button", function()
            local obj = frame_standee("g1")
            HudCompat.set_activated(obj, true)
            local touched = 0
            local real_c, real_r = obj.createButton, obj.removeButton
            obj.createButton = function(p)
                touched = touched + 1
                return real_c(p)
            end
            obj.removeButton = function(i)
                touched = touched + 1
                return real_r(i)
            end
            HudCompat.set_activated(obj, true)
            assert.are.equal(0, touched)
        end)

        it("a clear on a standee this session has already cleared touches no button", function()
            local obj, f = frame_standee("g1")
            HudCompat.set_activated(obj, false)
            f.flush()
            local removes = 0
            local real = obj.removeButton
            obj.removeButton = function(i)
                removes = removes + 1
                return real(i)
            end
            local reads = 0
            local real_get = obj.getButtons
            obj.getButtons = function()
                reads = reads + 1
                return real_get()
            end
            HudCompat.set_activated(obj, false)
            assert.are.equal(0, removes)
            assert.are.equal(0, reads, "a standee known to be clear is not swept again")
            assert.are.same({}, f.errors)
        end)

        it("resync rebuilds from the buttons on the table, not from what it remembers", function()
            -- After a load the tracker is empty while the saved standee still
            -- carries a marker. resync must sweep it.
            local obj, f = frame_standee("g_ready")
            obj.createButton({ click_function = HudCompat.ACTIVATED_LABEL_CLICK_FN, label = "ACTIVATED" })
            HudCompat._labelled["g_ready"] = false -- a stale memory says "clear"
            State.add_test_unit({ unit_id = "u_ready", guid = "g_ready", exhausted = false })
            _G.getObjectFromGUID = function(g) -- luacheck: ignore 122
                return g == "g_ready" and obj or nil
            end

            HudCompat.resync_activated_labels()
            f.flush()

            assert.are.equal(0, #f.markers())
            assert.are.same({}, f.errors)
        end)
    end)

    describe("6.3 the marker on the unit being activated", function()
        it("reads ACTIVATING while the unit is the current activation", function()
            local obj, f = frame_standee("g1")
            State.add_test_unit({ unit_id = "u1", guid = "g1", exhausted = true })
            State.current_activation = { unit_id = "u1" }
            HudCompat.set_activated(obj, true)
            f.flush()
            local m = f.markers()
            assert.are.equal(1, #m)
            assert.are.equal("ACTIVATING", m[1].label)
            assert.is_nil(m[1].tooltip:find("already", 1, true))
        end)

        it("an explicit activating flag wins when the activation is not open yet", function()
            -- Actions._begin_activation_commit paints before it opens
            -- State.current_activation.
            local obj, f = frame_standee("g1")
            HudCompat.set_activated(obj, true, true)
            f.flush()
            assert.are.equal("ACTIVATING", f.markers()[1].label)
        end)

        it("another exhausted unit still reads ACTIVATED", function()
            local obj, f = frame_standee("g2")
            State.add_test_unit({ unit_id = "u1", guid = "g1", exhausted = true })
            State.add_test_unit({ unit_id = "u2", guid = "g2", exhausted = true })
            State.current_activation = { unit_id = "u1" }
            HudCompat.set_activated(obj, true)
            f.flush()
            local m = f.markers()
            assert.are.equal("ACTIVATED", m[1].label)
            assert.is_truthy(m[1].tooltip:find("already activated", 1, true))
        end)

        it("switching ACTIVATING to ACTIVATED leaves exactly one marker", function()
            local obj, f = frame_standee("g1")
            HudCompat.set_activated(obj, true, true)
            f.flush()
            HudCompat.set_activated(obj, true, false)
            f.flush()
            local m = f.markers()
            assert.are.equal(1, #m)
            assert.are.equal("ACTIVATED", m[1].label)
            assert.are.same({}, f.errors)
        end)

        it("resync paints ACTIVATING on the current activation and ACTIVATED on the rest", function()
            local a, fa = frame_standee("ga")
            local b, fb = frame_standee("gb")
            State.add_test_unit({ unit_id = "ua", guid = "ga", exhausted = true })
            State.add_test_unit({ unit_id = "ub", guid = "gb", exhausted = true })
            State.current_activation = { unit_id = "ua" }
            _G.getObjectFromGUID = function(g) -- luacheck: ignore 122
                return ({ ga = a, gb = b })[g]
            end
            HudCompat.resync_activated_labels()
            fa.flush()
            fb.flush()
            assert.are.equal("ACTIVATING", fa.markers()[1].label)
            assert.are.equal("ACTIVATED", fb.markers()[1].label)
        end)
    end)
end)
