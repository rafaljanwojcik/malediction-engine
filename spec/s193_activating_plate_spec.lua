-- S193 online fix 6.3, end to end: the plate the REAL activation start paints.
--
-- Actions._begin_activation_commit paints the standee BEFORE it opens
-- State.current_activation, so it must name the plate itself:
-- `HudCompat.set_activated(obj, true, true)` (actions.lua). s193_activated_label_spec
-- pins HudCompat on its own; this file drives Actions.begin_activation (the
-- one production caller is Phases._action_activate, the action menu's
-- Activate) on a unit whose standee is a button-recording mock, and reads the
-- plate it was left wearing. Passing false, or dropping the third argument
-- (nil decides from State.current_activation, which is not open yet), paints
-- ACTIVATED / "already activated this round" on the unit that is activating.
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
require("effects.templates")
require("actions")
require("effects.spells")
require("phases")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

---A standee that records the buttons painted on it (TTS's createButton /
---getButtons / removeButton, removal applied at once).
local function standee(guid)
    local buttons = {}
    local obj = _tts_mock.make_object({ guid = guid })
    obj.getGUID = function()
        return guid
    end
    obj.call = function() end
    obj.createButton = function(p)
        table.insert(buttons, { click_function = p.click_function, label = p.label, tooltip = p.tooltip })
    end
    obj.getButtons = function()
        local out = {}
        for i, b in ipairs(buttons) do
            out[i] = { click_function = b.click_function, label = b.label, tooltip = b.tooltip, index = i - 1 }
        end
        return out
    end
    obj.removeButton = function(index)
        table.remove(buttons, index + 1)
        return true
    end
    local function plates()
        local out = {}
        for _, b in ipairs(buttons) do
            if b.click_function == HudCompat.ACTIVATED_LABEL_CLICK_FN then
                table.insert(out, b)
            end
        end
        return out
    end
    return obj, plates
end

describe("S193 6.3: the plate Actions.begin_activation paints", function()
    local saved_getObject, obj, plates

    before_each(function()
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        HudCompat._labelled = {}
        obj, plates = standee("g_u1")
        saved_getObject = _G.getObjectFromGUID
        _G.getObjectFromGUID = function(g) -- luacheck: ignore 122
            return g == "g_u1" and obj or nil
        end
        State.add_test_unit({ unit_id = "u1", guid = "g_u1", owner = "player1", exhausted = false })
        State.add_test_unit({ unit_id = "u2", guid = "g_u2", owner = "player1", exhausted = false })
        State.initiative = "player1"
    end)

    after_each(function()
        _G.getObjectFromGUID = saved_getObject -- luacheck: ignore 122
    end)

    local function assert_activating()
        assert.are.equal("u1", State.current_activation and State.current_activation.unit_id)
        local p = plates()
        assert.are.equal(1, #p, "exactly one engine plate on the standee")
        assert.are.equal("ACTIVATING", p[1].label)
        assert.are.equal("This unit is activating now", p[1].tooltip)
    end

    it("the unit starting its activation wears ACTIVATING, not ACTIVATED (sync caller)", function()
        local res = Actions.begin_activation("u1")
        assert.is_true(res and res.valid)
        assert_activating()
    end)

    it("the same through the continuation form the action menu uses", function()
        local got = nil
        Actions.begin_activation("u1", function(r)
            got = r
        end)
        assert.is_true(got and got.valid)
        assert_activating()
    end)

    it("a later activation of the round (no first-activator window) reads ACTIVATING too", function()
        -- The round's first activation passes the first_activator_declared
        -- window before the commit (the two tests above); a later one goes
        -- straight to it. The paint is in the commit either way.
        State.activation_order.last_player = "player2"
        Actions.begin_activation("u1")
        assert_activating()
    end)
end)
