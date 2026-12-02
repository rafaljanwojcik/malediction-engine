-- Tests for Setup.populate_decks_from_table aggregating multiple Deck objects
-- and loose Card objects per player zone.
require("spec.tts_mock")
require("lua.config")
require("lua.state")
require("lua.events")
require("lua.phases")
require("lua.ui")
require("lua.setup")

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

describe("Setup.populate_decks_from_table multi-deck aggregation", function()
    local make = _tts_mock.make_object
    local original_getAllObjects

    before_each(function()
        State.init()
        original_getAllObjects = _G.getAllObjects
        CARD_ID_MAP[99901] = "Multi Unit A"
        CARD_ID_MAP[99902] = "Multi Unit B"
        CARD_ID_MAP[99903] = "Multi Unit C"
        CARD_ID_MAP[99904] = "Multi Unit D"
        CARD_ID_MAP[99905] = "Multi Unit E"
        CARD_ID_MAP[99906] = "Multi Loose Card"
    end)

    after_each(function()
        _G.getAllObjects = original_getAllObjects
        CARD_ID_MAP[99901] = nil
        CARD_ID_MAP[99902] = nil
        CARD_ID_MAP[99903] = nil
        CARD_ID_MAP[99904] = nil
        CARD_ID_MAP[99905] = nil
        CARD_ID_MAP[99906] = nil
    end)

    it("aggregates multiple Deck objects and loose Cards in the same zone", function()
        local red_deck_a = make({
            type = "Deck",
            guid = "reddeckA",
            getGUID = function()
                return "reddeckA"
            end,
            getPosition = function()
                return { x = 0, y = 1, z = -13 }
            end,
            _contained_objects = {
                { CardID = 99901, GUID = "ra1", Nickname = "" },
                { CardID = 99902, GUID = "ra2", Nickname = "" },
            },
        })
        local red_deck_b = make({
            type = "Deck",
            guid = "reddeckB",
            getGUID = function()
                return "reddeckB"
            end,
            getPosition = function()
                return { x = 0, y = 1, z = -16 }
            end,
            _contained_objects = {
                { CardID = 99903, GUID = "rb1", Nickname = "" },
                { CardID = 99904, GUID = "rb2", Nickname = "" },
            },
        })
        local red_loose_card = make({
            type = "Card",
            guid = "redcard1",
            getGUID = function()
                return "redcard1"
            end,
            getPosition = function()
                return { x = 0, y = 1, z = -10 }
            end,
            _card_id = 99906,
        })
        _G.getAllObjects = function()
            return { red_deck_a, red_deck_b, red_loose_card }
        end

        Setup.populate_decks_from_table()

        assert.equals(5, #State.players.player1.deck)
        -- All entries should resolve through CARD_ID_MAP.
        local names = {}
        for _, n in ipairs(State.players.player1.deck) do
            names[n] = (names[n] or 0) + 1
        end
        assert.equals(1, names["Multi Unit A"])
        assert.equals(1, names["Multi Unit B"])
        assert.equals(1, names["Multi Unit C"])
        assert.equals(1, names["Multi Unit D"])
        assert.equals(1, names["Multi Loose Card"])
    end)

    it("trusts an importer card's nickname over a colliding TTS-assigned CardID", function()
        -- Measured live 2026-09-05: deck-importer cards get arbitrary
        -- TTS-assigned CardIDs that can collide with real mapped IDs — an
        -- imported Warden's Lancer carried CardID 17600 = Price of Devotion
        -- and was ingested as the wrong card. Importer cards are recognizable
        -- by their carde.io face URL; for them the CardID is noise and the
        -- nickname is authoritative.
        CARD_ID_MAP[99907] = "Wrong Physical Card"
        local imported_deck = make({
            type = "Deck",
            guid = "importdeck",
            getGUID = function()
                return "importdeck"
            end,
            getPosition = function()
                return { x = 0, y = 1, z = 13 }
            end,
            _contained_objects = {
                {
                    CardID = 99907,
                    GUID = "im1",
                    Nickname = "Warden's Lancer",
                    CustomDeck = {
                        ["999"] = {
                            FaceURL = "https://storage.googleapis.com/cardeio-images/malediction/cards/tts/HOTC-1.png",
                        },
                    },
                },
                -- A physical mod card in the same scan must keep resolving
                -- through the map (steamusercontent face, empty nickname).
                {
                    CardID = 99905,
                    GUID = "im2",
                    Nickname = "",
                    CustomDeck = {
                        ["999"] = {
                            FaceURL = "https://steamusercontent-a.akamaihd.net/ugc/123/ABC/",
                        },
                    },
                },
            },
        })
        _G.getAllObjects = function()
            return { imported_deck }
        end

        Setup.populate_decks_from_table()

        CARD_ID_MAP[99907] = nil

        local names = {}
        for _, n in ipairs(State.players.player2.deck) do
            names[n] = (names[n] or 0) + 1
        end
        assert.equals(1, names["Warden's Lancer"], "imported card must keep its nickname")
        assert.is_nil(names["Wrong Physical Card"], "colliding CardID must not win over the nickname")
        assert.equals(1, names["Multi Unit E"], "physical card must still resolve via CARD_ID_MAP")
    end)

    it("Config.map_card_id returns nil for carde.io-faced cards, map hit otherwise", function()
        CARD_ID_MAP[99907] = "Wrong Physical Card"
        local imported_cd = {
            ["201"] = { FaceURL = "https://storage.googleapis.com/cardeio-images/malediction/cards/tts/PE-1.png" },
        }
        local physical_cd = {
            ["201"] = { FaceURL = "https://steamusercontent-a.akamaihd.net/ugc/123/ABC/" },
        }
        assert.is_nil(Config.map_card_id(99907, imported_cd))
        assert.equals("Wrong Physical Card", Config.map_card_id(99907, physical_cd))
        assert.equals("Wrong Physical Card", Config.map_card_id(99907, nil))
        assert.is_nil(Config.map_card_id(nil, nil))
        CARD_ID_MAP[99907] = nil
    end)

    it("reports total aggregated count in deck-scan diagnostic", function()
        local captured = {}
        local original_printToAll = _G.printToAll
        _G.printToAll = function(msg, _color)
            table.insert(captured, msg)
        end

        local red_deck_a = make({
            type = "Deck",
            guid = "reddeckA2",
            getGUID = function()
                return "reddeckA2"
            end,
            getPosition = function()
                return { x = 0, y = 1, z = -13 }
            end,
            _contained_objects = {
                { CardID = 99901, GUID = "ra1", Nickname = "" },
                { CardID = 99902, GUID = "ra2", Nickname = "" },
            },
        })
        local red_deck_b = make({
            type = "Deck",
            guid = "reddeckB2",
            getGUID = function()
                return "reddeckB2"
            end,
            getPosition = function()
                return { x = 0, y = 1, z = -16 }
            end,
            _contained_objects = {
                { CardID = 99903, GUID = "rb1", Nickname = "" },
                { CardID = 99904, GUID = "rb2", Nickname = "" },
            },
        })
        local red_loose_card = make({
            type = "Card",
            guid = "redcard2",
            getGUID = function()
                return "redcard2"
            end,
            getPosition = function()
                return { x = 0, y = 1, z = -10 }
            end,
            _card_id = 99906,
        })
        local blue_deck = make({
            type = "Deck",
            guid = "bluedeckMulti",
            getGUID = function()
                return "bluedeckMulti"
            end,
            getPosition = function()
                return { x = 0, y = 1, z = 13 }
            end,
            _contained_objects = {
                { CardID = 99905, GUID = "bm1", Nickname = "" },
            },
        })
        _G.getAllObjects = function()
            return { red_deck_a, red_deck_b, red_loose_card, blue_deck }
        end

        Setup.populate_decks_from_table()

        _G.printToAll = original_printToAll

        local found_diag = false
        for _, msg in ipairs(captured) do
            if msg:find("player1=5", 1, true) and msg:find("player2=1", 1, true) then
                found_diag = true
                break
            end
        end
        assert.is_true(found_diag, "expected deck-scan diagnostic to report player1=5, player2=1")
    end)
end)
