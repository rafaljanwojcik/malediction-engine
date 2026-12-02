-- S51 / CA-58 (fix round, F1): the draw-deck zone scan must not adopt the
-- Deck Importer's "Side Deck".
--
-- CA-58 excluded the "Side Deck" from `Setup.populate_decks_from_table` only.
-- `Bridge._resolve_deck`'s zone-scan fallback still accepted it: the Side Deck
-- sits at (+-17, 0.77, +-17) -- distance 4 from DECK_HOME (+-17, -+13), inside
-- DECK_HOME_RADIUS 8; |z| = 17 < DECK_SCAN_Z_LIMIT 18; x = 17 is outside both
-- decoy bands {20, 23}. So the moment the main deck's cached GUID stops
-- resolving (the deck collapses to a lone Card, or a take path clears the
-- cache) the Side Deck was CACHED as the seat's draw deck, and every later draw
-- came off it.
--
-- The claim under test is the scan's own: a Deck named "Side Deck" is never a
-- candidate, and the cache is never pointed at it.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("movement")
require("phases")
require("bridge")

describe("S51 CA-58 Bridge zone scan skips the importer's Side Deck", function()
    local SIDE_POS = {
        player1 = { x = 17, y = 0.77, z = -17 },
        player2 = { x = -17, y = 0.77, z = 17 },
    }
    local HOME_POS = {
        player1 = { x = 17, y = 1.05, z = -13 },
        player2 = { x = -17, y = 1.05, z = 13 },
    }

    local objects
    local side_takes

    before_each(function()
        _tts_mock.snapshot()
        objects = {}
        side_takes = 0
        Bridge._deck_guids = { player1 = "stale_main_p1", player2 = "stale_main_p2" }
        Bridge._deck_objects = {}
        -- The main deck's cached GUID no longer resolves (collapsed / taken).
        _G.getObjectFromGUID = function()
            return nil
        end
        _G.getAllObjects = function()
            return objects
        end
    end)

    after_each(function()
        _tts_mock.restore()
    end)

    local function make_deck(guid, name, pos)
        return _tts_mock.make_object({
            type = "Deck",
            tag = "Deck",
            guid = guid,
            getName = function()
                return name
            end,
            getPosition = function()
                return pos
            end,
            getData = function()
                return { ContainedObjects = { { Nickname = "Sideboard Card", GUID = guid .. "_row" } } }
            end,
            takeObject = function()
                side_takes = side_takes + 1
                return _tts_mock.make_object({ type = "Card" })
            end,
        })
    end

    local function make_lone_card(guid, name, pos)
        return _tts_mock.make_object({
            type = "Card",
            tag = "Card",
            guid = guid,
            getName = function()
                return name
            end,
            getPosition = function()
                return pos
            end,
            isSmoothMoving = function()
                return false
            end,
        })
    end

    for _, pk in ipairs({ "player1", "player2" }) do
        local stale = (pk == "player1") and "stale_main_p1" or "stale_main_p2"

        it(pk .. ": a Side Deck alone at the sideboard spot is NOT resolved as the draw deck, nor cached", function()
            local side = make_deck("sideD_" .. pk, "Side Deck", SIDE_POS[pk])
            objects = { side }

            assert.is_nil(Bridge._resolve_deck(pk))
            assert.are.equal(stale, Bridge._deck_guids[pk], "the cache was not repointed at the Side Deck")
            assert.is_nil(Bridge._deck_objects[pk])
        end)

        it(
            pk .. ": with a lone main Card at home and the Side Deck beside it, the Deck scan still answers nil",
            function()
                local side = make_deck("sideD_" .. pk, "Side Deck", SIDE_POS[pk])
                local lone = make_lone_card("lone_" .. pk, "Lone Main", HOME_POS[pk])
                objects = { side, lone }

                assert.is_nil(Bridge._resolve_deck(pk))
                assert.are.equal(stale, Bridge._deck_guids[pk])
            end
        )

        it(pk .. ": a real (unnamed) deck is still found with the Side Deck present", function()
            local side = make_deck("sideD_" .. pk, "Side Deck", SIDE_POS[pk])
            local main = make_deck("main_" .. pk, "", HOME_POS[pk])
            -- Side Deck listed FIRST: ordering must not matter.
            objects = { side, main }

            assert.are.equal(main, Bridge._resolve_deck(pk))
            assert.are.equal("main_" .. pk, Bridge._deck_guids[pk])
        end)

        it(pk .. ": a real deck dragged onto the sideboard spot, but NOT named Side Deck, is still found", function()
            -- The skip is by exact name, not by position: the filter must not
            -- widen into a positional exclusion zone.
            local moved = make_deck("main_" .. pk, "", SIDE_POS[pk])
            objects = { moved }

            assert.are.equal(moved, Bridge._resolve_deck(pk))
        end)
    end

    it("Bridge.draw_card with a lone main card at home never takes from the Side Deck", function()
        local side = make_deck("sideD", "Side Deck", SIDE_POS.player1)
        local lone = make_lone_card("lone_main", "Lone Main", HOME_POS.player1)
        objects = { side, lone }
        Phases._draw_card = function()
            return "Lone Main"
        end
        local moved_to_hand = {}
        Bridge.move_card_to_hand = function(pk, guid)
            table.insert(moved_to_hand, { pk = pk, guid = guid })
            return true
        end
        _G.printToAll = function() end

        assert.are.equal("Lone Main", Bridge.draw_card("player1"))

        assert.are.equal(0, side_takes, "nothing was taken off the Side Deck")
        assert.are.equal("stale_main_p1", Bridge._deck_guids.player1)
        assert.are.equal(1, #moved_to_hand, "the lone main card went to hand instead")
        assert.are.equal("lone_main", moved_to_hand[1].guid)
    end)
end)
