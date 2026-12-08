-- Owner fix 2026-12-08: the slot pickers' prompt said "(1 options)" for one
-- option (seen live on Fervor's "spend how much echo").
require("config")
require("cards")
require("state")
require("events")
require("bridge")
require("hud_compat")
require("ui")

describe("owner fix 2026-12-08: the slot prompt's option count", function()
    local seen

    local function capture(...)
        for _, v in ipairs({ ... }) do
            if type(v) == "string" then
                table.insert(seen, v)
            elseif type(v) == "table" then
                for _, w in pairs(v) do
                    if type(w) == "string" then
                        table.insert(seen, w)
                    end
                end
            end
        end
    end

    local function shown(needle)
        for _, s in ipairs(seen) do
            if s:find(needle, 1, true) then
                return true
            end
        end
        return false
    end

    before_each(function()
        _tts_mock.snapshot()
        State.init()
        seen = {}
        UI.setValue = capture -- luacheck: ignore 122
        UI.setAttribute = capture -- luacheck: ignore 122
        UI.setAttributes = capture -- luacheck: ignore 122
        UI_Decision._show_card_pick_panel = function()
            return true
        end
    end)

    after_each(function()
        _tts_mock.restore()
    end)

    it("one amount reads (1 option)", function()
        UI_Decision._show_spell_slot_number({
            type = "action_select_spell_slot_number",
            context = { prompt = "Fervor: spend how much echo", options = { { value = 1, label = "1" } } },
        })
        assert.is_true(shown("(1 option)"), table.concat(seen, " | "))
        assert.is_false(shown("(1 options)"))
    end)

    it("two amounts still read (2 options)", function()
        UI_Decision._show_spell_slot_number({
            type = "action_select_spell_slot_number",
            context = { prompt = "Fervor", options = { { value = 1, label = "1" }, { value = 2, label = "2" } } },
        })
        assert.is_true(shown("(2 options)"), table.concat(seen, " | "))
    end)

    it("the mode picker says (1 option) too", function()
        UI_Decision._show_spell_slot_mode({
            type = "action_select_spell_slot_mode",
            context = { prompt = "Pick", options = { { value = "a", label = "A" } } },
        })
        assert.is_true(shown("(1 option)"), table.concat(seen, " | "))
        assert.is_false(shown("(1 options)"))
    end)
end)
