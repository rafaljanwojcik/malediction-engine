-- The Deck Importer and the official deck builder's move (2026-12-07).
--
-- The official deck builder moved from malediction.play.carde.io to
-- malediction.gg/play-network/decks. Its Export Deck window gives a full
-- "JSON URL" (https://malediction.gg/wp-json/malediction/v1/deck/<id>/tts)
-- whose cards carry word card types ("unit", "spell", ...) and images on
-- malediction.gg. That is what the official mod's New Importer tiles read, and
-- what the official mod's DECK IMPORTER button opens. Owner: "it should work
-- the same as in official mod".
require("spec.tts_mock")
require("lua.config")
require("lua.state")
require("lua.events")
require("lua.movement")
require("lua.geometry")
require("lua.terrain")
require("lua.placement")
require("lua.phases")
require("lua.ui")
require("lua.bridge")
require("lua.setup")
require("lua.setup_compat")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("the Deck Importer after the deck builder's move", function()
    before_each(function()
        State.init()
        Events.reset()
    end)

    it("the DECK IMPORTER button opens the New Importer tiles, as the official mod does", function()
        local requested = {}
        _G.getObjectFromGUID = function(guid)
            table.insert(requested, guid)
            return { setPosition = function() end, lock = function() end }
        end
        showNewDeckSpawner({ color = "Red" })
        showNewDeckSpawner({ color = "Blue" })
        assert.are.same({ Config.GUIDS.red_new_deck_spawner, Config.GUIDS.blue_new_deck_spawner }, requested)
        assert.are.same({ "e1e9b1", "629d05" }, requested)
    end)

    it("the instructions name the new deck builder and its JSON URL, not the old site", function()
        local set_attrs = {}
        _G.UI.setAttribute = function(id, attr, value)
            set_attrs[id] = set_attrs[id] or {}
            set_attrs[id][attr] = value
        end
        Setup.select_seeker("red", "none")
        Setup.select_seeker("blue", "none")
        Setup.confirm_seeker_selection()

        local tip = set_attrs["tooltipText"] and set_attrs["tooltipText"]["text"] or ""
        assert.is_truthy(tip:find("https://malediction.gg/play-network/decks", 1, true))
        assert.is_truthy(tip:find("Export Deck", 1, true))
        assert.is_truthy(tip:find("JSON URL", 1, true))
        assert.is_truthy(tip:find("DECK IMPORTER", 1, true))
        assert.is_nil(tip:find("carde.io", 1, true))
        assert.is_nil(tip:find("Copy TTS Code", 1, true))
    end)

    describe("Config.map_card_id", function()
        local saved_map

        before_each(function()
            saved_map = CARD_ID_MAP
            _G.CARD_ID_MAP = { [100] = "Mapped Card" }
        end)

        after_each(function()
            _G.CARD_ID_MAP = saved_map
        end)

        it("does not resolve a card imported from the new deck builder by its colliding CardID", function()
            -- a real face from the new export, 2026-12-07
            local sheet = { ["1"] = { FaceURL = "https://malediction.gg/wp-content/uploads/2025/03/ITEM-129.jpg" } }
            assert.is_nil(Config.map_card_id(100, sheet))
        end)

        it("still does not resolve a card imported from the old deck builder", function()
            local face = "https://storage.googleapis.com/cardeio-images/malediction/cards/tts/PE-47.png"
            assert.is_nil(Config.map_card_id(100, { ["1"] = { FaceURL = face } }))
        end)

        it("still resolves the mod's own cards", function()
            local sheet = { ["1"] = { FaceURL = "https://steamusercontent-a.akamaihd.net/ugc/some_sheet/" } }
            assert.are.equal("Mapped Card", Config.map_card_id(100, sheet))
            assert.are.equal("Mapped Card", Config.map_card_id(100, nil))
        end)
    end)
end)
