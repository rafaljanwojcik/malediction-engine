-- S253: the Deck Importer's instructions (owner, 2026-12-16).
--
-- With a seat on "custom deck" the mod's Tooltip window carries the import steps. It sat under the SETUP READY
-- prompt and showed three lines of the text. Now: below the prompt, tall enough for the whole text, titled "Deck
-- Importer", and the DECK IMPORTER button is wide enough for its label on one line.
--
-- The window's text row has no id in the mod's document, and a row's height cannot be set without one (seen live:
-- the taller scroll area alone draws the text over the title). UI_Engine.name_tooltip_row gives it one when the
-- engine installs its own document.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("movement")
require("geometry")
require("engagement")
require("phases")
require("bridge")
require("ui")
require("setup")

local function mod_xml()
    local f = assert(io.open("mod_extracts/xml_ui.xml", "r"), "mod_extracts/xml_ui.xml is missing")
    local text = f:read("*a")
    f:close()
    return text
end

describe("S253 the Deck Importer's instructions", function()
    local writes

    before_each(function()
        _tts_mock.snapshot()
        writes = {}
        rawset(UI, "setAttribute", function(id, attr, value)
            writes[id .. "." .. attr] = value
        end)
        UI_Engine._tooltip_row_named = nil
    end)

    after_each(function()
        UI_Engine._tooltip_row_named = nil
        _tts_mock.restore()
    end)

    describe("A. the text row gets an id", function()
        it("A1. in the mod's own document: one id, on the row that holds the text scroll", function()
            local xml = mod_xml()
            local out, ok = UI_Engine.name_tooltip_row(xml)
            assert.is_true(ok)
            local at = out:find('<Row id="tooltipTextRow" preferredHeight="120"', 1, true)
            assert.is_truthy(at)
            assert.is_nil(out:find('id="tooltipTextRow"', at + 10, true), "named twice")
            -- nothing else changed, and the scroll view is the next thing in that row
            assert.are.equal(#xml + #' id="tooltipTextRow"', #out)
            local scroll = out:find('id="tooltipTextScroll"', at, true)
            assert.is_truthy(scroll)
            assert.is_nil(out:sub(at + 5, scroll):find("<Row", 1, true), "another row lies between")
        end)

        it("A2. a second pass changes nothing", function()
            local once = UI_Engine.name_tooltip_row(mod_xml())
            local twice, ok = UI_Engine.name_tooltip_row(once)
            assert.is_true(ok)
            assert.are.equal(once, twice)
        end)

        it("A3. a document without the window, or with a different row, is returned as it came", function()
            for _, xml in ipairs({
                "",
                '<Panel id="other" />',
                '<Row preferredHeight="90"><VerticalScrollView id="tooltipTextScroll" /></Row>',
                '<Row preferredHeight="120"><Text /></Row><Row><VerticalScrollView id="tooltipTextScroll" /></Row>',
            }) do
                local out, ok = UI_Engine.name_tooltip_row(xml)
                assert.is_false(ok, xml)
                assert.are.equal(xml, out)
            end
        end)

        -- onLoad (lua/main.lua) installs the document; no spec runs it, so this reads its source. The first build
        -- put the call in UI_Engine.init, which the game never runs: seen live as "row named: nil".
        it("A4. onLoad names the row in the document it installs and records the answer", function()
            local f = assert(io.open("lua/main.lua", "r"))
            local src = f:read("*a")
            f:close()
            local call = src:find("UI_Engine.name_tooltip_row(base_xml)", 1, true)
            local flag = src:find("UI_Engine._tooltip_row_named = named", 1, true)
            local install = src:find("UI.setXml(", 1, true)
            assert.is_truthy(call)
            assert.is_truthy(flag)
            assert.is_true(call < install and flag < install, "the row is named after the document is installed")
        end)
    end)

    describe("B. Setup.show_importer_help", function()
        it("B1. below the prompt, titled, the text set, the button wide", function()
            UI_Engine._tooltip_row_named = true
            Setup.show_importer_help()
            assert.are.equal("true", writes["tooltipWindow.active"])
            assert.are.equal("true", writes["deckNewSpawnerPanel.active"])
            assert.are.equal("-30 -290", writes["tooltipWindow.offsetXY"])
            assert.are.equal("Deck Importer", writes["tooltipTitle.text"])
            assert.is_truthy(writes["tooltipText.text"]:find("https://malediction.gg/play-network/decks", 1, true))
            assert.are.equal("180", writes["deckNewSpawnerPanel.width"])
            assert.are.equal("180", writes["deckNewSpawnerButton.width"])
            assert.are.equal("44", writes["deckNewSpawnerPanel.height"])
            assert.are.equal("44", writes["deckNewSpawnerButton.height"])
            assert.are.equal("-20 -140", writes["deckNewSpawnerPanel.offsetXY"])
            -- Play Again (60 high) stays clear below the importer button (44 high): 210 - 30 > 140 + 22
            assert.are.equal("-20 -210", writes["playAgainPanel.offsetXY"])
            assert.is_true(210 - 30 > 140 + 22)
        end)

        it("B2. tall enough for the whole text: window, row and scroll area together", function()
            UI_Engine._tooltip_row_named = true
            Setup.show_importer_help()
            assert.are.equal("350", writes["tooltipWindow.height"])
            assert.are.equal("290", writes["tooltipTextRow.preferredHeight"])
            assert.are.equal("290", writes["tooltipTextScroll.height"])
            -- the window ends above the button: 290 + 350 = 640 from the top of a 1080 screen; the button's top
            -- is at 540 + 140 - 22 = 658
            assert.is_true(290 + 350 < 540 + 140 - 22)
        end)

        it("B3. when the row has no id, no height is touched (a taller scroll alone covers the title)", function()
            UI_Engine._tooltip_row_named = false
            Setup.show_importer_help()
            assert.is_nil(writes["tooltipWindow.height"])
            assert.is_nil(writes["tooltipTextRow.preferredHeight"])
            assert.is_nil(writes["tooltipTextScroll.height"])
            assert.are.equal("-30 -290", writes["tooltipWindow.offsetXY"])
            assert.are.equal("Deck Importer", writes["tooltipTitle.text"])
        end)
    end)
end)
