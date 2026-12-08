-- Owner fix 2026-12-08: the activation marker covered the Target button.
--
-- The marker (HudCompat, "ACTIVATING" / "ACTIVATED", onActivatedLabelClick, a
-- do-nothing click) sits at local (0, 2.9, 0); the engine's unit click buttons
-- (Bridge: Activate / Target / Melee / Ranged / Claim) at (0, 2, z) with the
-- same x and z. From a top-down camera the marker lies over the middle of the
-- button, so a click there hit the marker (seen live casting a spell on the
-- active unit: only a 2-3 pixel edge of Target was clickable). Now a standee
-- carrying an engine click button does not wear the marker; it comes back
-- when the buttons are cleared, and a repaint never doubles it.
require("config")
require("state")
require("events")
require("bridge")
require("hud_compat")

---A standee whose button list behaves like TTS within ONE frame (the S193 S1A
---model, spec/s193_activated_label_spec.lua): removeButton takes effect at
---`flush`, and a second removeButton on a doomed index is the logged error.
local function frame_standee(guid)
    local buttons, doomed, errors = {}, {}, {}
    local obj = { call = function() end }
    obj.getGUID = function()
        return guid
    end
    obj.getPosition = function()
        return { x = 0, y = 1, z = 0 }
    end
    obj.getRotation = function()
        return { x = 0, y = 0, z = 0 }
    end
    obj.createButton = function(p)
        table.insert(buttons, { click_function = p.click_function, label = p.label, index = #buttons })
    end
    obj.getButtons = function()
        local snap = {}
        for i, b in ipairs(buttons) do
            snap[i] = { click_function = b.click_function, label = b.label, index = b.index }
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
    local function labels(fn)
        flush()
        local out = {}
        for _, b in ipairs(buttons) do
            if fn == nil or b.click_function == fn then
                table.insert(out, b.label)
            end
        end
        return out
    end
    return obj, { errors = errors, flush = flush, labels = labels }
end

describe("owner fix 2026-12-08: the activation marker gives way to a click button", function()
    local objs, ctl
    local saved_getObject

    local function markers(guid)
        return ctl[guid].labels(HudCompat.ACTIVATED_LABEL_CLICK_FN)
    end

    local function unit(uid, owner, exhausted)
        State.add_test_unit({ unit_id = uid, guid = uid, owner = owner, position = { 0, 1, 0 } })
        State.units[uid].exhausted = exhausted
        objs[uid], ctl[uid] = frame_standee(uid)
    end

    before_each(function()
        _tts_mock.snapshot()
        State.init()
        HudCompat.reset_labels()
        Bridge._unit_buttons = {}
        saved_getObject = _G.getObjectFromGUID
        objs, ctl = {}, {}
        _G.getObjectFromGUID = function(g) -- luacheck: ignore 122
            return objs[g]
        end
        -- act: the active unit (ACTIVATING); done: an exhausted enemy
        -- (ACTIVATED); fresh: a ready unit (no marker); far: an exhausted
        -- unit that is never given a button.
        unit("act", "player1", true)
        unit("done", "player2", true)
        unit("fresh", "player2", false)
        unit("far", "player2", true)
        State.current_activation = { unit_id = "act", player_key = "player1", ap = 2 }
        for _, uid in ipairs({ "act", "done", "fresh", "far" }) do
            HudCompat.set_activated(objs[uid], State.units[uid].exhausted)
            ctl[uid].flush()
        end
        assert.are.same({ "ACTIVATING" }, markers("act"), "PRECONDITION")
        assert.are.same({ "ACTIVATED" }, markers("done"), "PRECONDITION")
        assert.are.same({ "ACTIVATED" }, markers("far"), "PRECONDITION")
    end)

    after_each(function()
        _G.getObjectFromGUID = saved_getObject -- luacheck: ignore 122
        HudCompat.reset_labels()
        Bridge._unit_buttons = {}
        _tts_mock.restore()
    end)

    local function no_errors()
        for uid, c in pairs(ctl) do
            assert.are.same({}, c.errors, "no removeButton error on " .. uid)
        end
    end

    it("a spell Target on the active unit: no ACTIVATING over it; other units keep theirs", function()
        Bridge.show_spell_target_buttons({ { unit_id = "act" }, { unit_id = "fresh" } })
        assert.are.same({ "Target" }, ctl.act.labels(), "only the Target is on the active unit")
        assert.are.same({ "Target" }, ctl.fresh.labels())
        assert.are.same({ "ACTIVATED" }, markers("done"), "a unit with no button keeps its marker")
        assert.are.same({ "ACTIVATED" }, markers("far"))
        no_errors()
    end)

    it("the label comes back, once, when the buttons clear (confirm / cancel)", function()
        Bridge.show_spell_target_buttons({ { unit_id = "act" } })
        ctl.act.flush()
        Bridge.clear_unit_buttons()
        assert.are.same({ "ACTIVATING" }, ctl.act.labels())
        Bridge.clear_unit_buttons() -- a second clear (cancel after cancel) changes nothing
        assert.are.same({ "ACTIVATING" }, ctl.act.labels())
        assert.are.same({}, ctl.fresh.labels(), "a ready unit gets no marker from the restore")
        no_errors()
    end)

    it("an exhausted enemy's ACTIVATED gives way to an attack Target too, and comes back", function()
        Bridge.show_attack_target_buttons({ { unit_id = "done" } }, "attack")
        assert.are.same({ "Target" }, ctl.done.labels())
        assert.are.same({ "ACTIVATING" }, markers("act"), "the active unit has no button: its marker stays")
        Bridge.clear_unit_buttons()
        assert.are.same({ "ACTIVATED" }, ctl.done.labels())
        no_errors()
    end)

    it("the split Melee / Ranged pair is covered the same way", function()
        Bridge.show_attack_target_buttons({ { unit_id = "done", also_ranged = true } }, "attack")
        assert.are.same({ "Melee", "Ranged" }, ctl.done.labels())
        Bridge.clear_unit_buttons()
        assert.are.same({ "ACTIVATED" }, ctl.done.labels())
    end)

    it("a prompt replaced by another: the unit left out gets its marker back, no doubles", function()
        Bridge.show_spell_target_buttons({ { unit_id = "act" }, { unit_id = "done" } })
        ctl.act.flush()
        ctl.done.flush()
        -- same frame: the next prompt's painter clears and repaints
        Bridge.show_attack_target_buttons({ { unit_id = "done" } }, "attack")
        assert.are.same({ "ACTIVATING" }, ctl.act.labels(), "act has no button now: marker back")
        assert.are.same({ "Target" }, ctl.done.labels(), "done still has one: no marker, no double")
        Bridge.clear_unit_buttons()
        assert.are.same({ "ACTIVATED" }, ctl.done.labels())
        assert.are.same({ "ACTIVATING" }, ctl.act.labels(), "exactly one")
        no_errors()
    end)

    it("repainting the same set touches no marker and never doubles one", function()
        -- One repaint per frame: three same-frame repaints make the existing
        -- Target sweep in clear_unit_buttons name a doomed index (its own,
        -- pre-existing behaviour -- not the marker's).
        for _ = 1, 3 do
            Bridge.show_spell_target_buttons({ { unit_id = "act" } })
            ctl.act.flush()
        end
        assert.are.same({ "Target" }, ctl.act.labels())
        Bridge.clear_unit_buttons()
        assert.are.same({ "ACTIVATING" }, ctl.act.labels())
        no_errors()
    end)

    it("a marker change while held off is what comes back (the activation ended under the buttons)", function()
        Bridge.show_spell_target_buttons({ { unit_id = "act" } })
        HudCompat.set_activated(objs.act, true, false) -- end of activation: ACTIVATED
        assert.are.same({ "Target" }, ctl.act.labels(), "still nothing over the Target")
        Bridge.clear_unit_buttons()
        assert.are.same({ "ACTIVATED" }, ctl.act.labels())
    end)

    it("a refresh while held off (set_activated false) restores no marker", function()
        Bridge.show_spell_target_buttons({ { unit_id = "done" } })
        HudCompat.set_activated(objs.done, false)
        Bridge.clear_unit_buttons()
        assert.are.same({}, ctl.done.labels())
    end)

    it("the Claim and Activate painters hold the marker off too", function()
        Bridge.show_claim_buttons("player2", { { unit_id = "done", husk_id = "h" } })
        assert.are.same({ "Claim" }, ctl.done.labels())
        Bridge.show_activate_buttons("player2", { { unit_id = "fresh", guid = "fresh" } })
        assert.are.same({ "ACTIVATED" }, ctl.done.labels(), "the Claim went: its marker is back")
        assert.are.same({ "Activate" }, ctl.fresh.labels())
        Bridge.clear_unit_buttons()
        assert.are.same({}, ctl.fresh.labels(), "a ready unit: no marker before, none after")
        no_errors()
    end)

    it("a resync (load / re-push) while held off paints nothing over the button", function()
        Bridge.show_spell_target_buttons({ { unit_id = "act" } })
        HudCompat.resync_activated_labels()
        assert.are.same({ "Target" }, ctl.act.labels())
        Bridge.clear_unit_buttons()
        assert.are.same({ "ACTIVATING" }, ctl.act.labels())
    end)

    it("a new game (reset_labels) forgets every held-off standee", function()
        Bridge.show_spell_target_buttons({ { unit_id = "act" } })
        HudCompat.reset_labels()
        assert.are.same({}, HudCompat._label_hidden)
        assert.are.same({}, HudCompat._label_wanted)
    end)

    it("a standee that vanished while held off is forgotten on clear", function()
        Bridge.show_spell_target_buttons({ { unit_id = "act" } })
        objs.act = nil
        Bridge.clear_unit_buttons()
        assert.is_nil(HudCompat._label_hidden.act)
        assert.is_nil(HudCompat._label_wanted.act)
    end)
end)
