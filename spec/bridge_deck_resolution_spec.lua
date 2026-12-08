-- Specs for resilient deck-object resolution in Bridge.
-- Validates the GUID-based fallback chain and pcall-guarded physical ops.
require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("phases")
require("bidding")
require("bridge")

---Build a deck-shaped mock with given GUID and overrides.
---Replaces the default self-requiring getGUID with a closure so it matches
---TTS's dot-style call convention `obj.getGUID()`.
---@param guid string
---@param overrides table|nil
---@return table
local function make_deck(guid, overrides)
    overrides = overrides or {}
    overrides.type = overrides.type or "Deck"
    overrides.guid = guid
    if overrides.getGUID == nil then
        overrides.getGUID = function()
            return guid
        end
    end
    return _tts_mock.make_object(overrides)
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

describe("Bridge deck resolution", function()
    local original_getObjectFromGUID
    local original_getAllObjects

    before_each(function()
        State.init()
        Events.reset()
        Bridge._deck_objects = {}
        Bridge._deck_guids = { player1 = nil, player2 = nil }
        original_getObjectFromGUID = _G.getObjectFromGUID
        original_getAllObjects = _G.getAllObjects
    end)

    after_each(function()
        _G.getObjectFromGUID = original_getObjectFromGUID
        _G.getAllObjects = original_getAllObjects
    end)

    -- ===================================================================
    -- Layer 1: resolution helper
    -- ===================================================================

    describe("_resolve_deck", function()
        it("resolves via getObjectFromGUID using the cached GUID", function()
            local deck = make_deck("deck-fresh")
            Bridge.set_deck_object("player1", deck)
            _G.getObjectFromGUID = function(guid)
                if guid == "deck-fresh" then
                    return deck
                end
                return nil
            end

            local resolved = Bridge._resolve_deck("player1")
            assert.are.equal(deck, resolved)
        end)

        it("falls back to getObjectFromGUID when cached userdata getGUID throws", function()
            -- Set the deck while it's healthy so the GUID gets cached.
            local deck = make_deck("deck-stale")
            Bridge.set_deck_object("player1", deck)
            -- Then break the cached wrapper (simulates a destroyed C# ref).
            deck.getGUID = function()
                error("stale ref")
            end

            local fresh = make_deck("deck-stale") -- Same GUID, fresh wrapper
            _G.getObjectFromGUID = function(guid)
                if guid == "deck-stale" then
                    return fresh
                end
                return nil
            end

            local resolved = Bridge._resolve_deck("player1")
            assert.are.equal(fresh, resolved)
            -- Cache should now point at the fresh object
            assert.are.equal(fresh, Bridge._deck_objects.player1)
        end)

        it("scans getAllObjects for a Deck in the player1 zone (z<-5) when GUID lookup fails", function()
            local stale = make_deck("deck-gone", {
                getGUID = function()
                    error("stale ref")
                end,
            })
            Bridge.set_deck_object("player1", stale)

            _G.getObjectFromGUID = function()
                return nil
            end

            -- x=17 matches player1's own deck zone (DECK_ZONE_X.player1);
            -- _try_zone_scan requires that in addition to z<-5 so a
            -- discard/banish pile at the same z sign is never mistaken for
            -- the deck (round-2 review finding 1).
            local found_deck = make_deck("deck-newguid", {
                getPosition = function()
                    return { x = 17, y = 1, z = -10 }
                end,
            })
            local wrong_zone = make_deck("deck-other", {
                getPosition = function()
                    return { x = 0, y = 1, z = 10 }
                end,
            })
            local non_deck = _tts_mock.make_object({
                type = "Card",
                guid = "card-x",
                getPosition = function()
                    return { x = 17, y = 1, z = -10 }
                end,
            })
            _G.getAllObjects = function()
                return { non_deck, wrong_zone, found_deck }
            end

            local resolved = Bridge._resolve_deck("player1")
            assert.are.equal(found_deck, resolved)
            assert.are.equal("deck-newguid", Bridge._deck_guids.player1)
            assert.are.equal(found_deck, Bridge._deck_objects.player1)
        end)

        it("scans getAllObjects for a Deck in the player2 zone (z>5)", function()
            _G.getObjectFromGUID = function()
                return nil
            end

            -- x=-17 matches player2's own deck zone (DECK_ZONE_X.player2) --
            -- see the previous test's note (round-2 review finding 1).
            local p2_deck = make_deck("deck-p2", {
                getPosition = function()
                    return { x = -17, y = 1, z = 12 }
                end,
            })
            local p1_deck = make_deck("deck-p1", {
                getPosition = function()
                    return { x = 0, y = 1, z = -8 }
                end,
            })
            _G.getAllObjects = function()
                return { p1_deck, p2_deck }
            end

            local resolved = Bridge._resolve_deck("player2")
            assert.are.equal(p2_deck, resolved)
            assert.are.equal("deck-p2", Bridge._deck_guids.player2)
        end)

        it("returns nil when no deck is recoverable", function()
            _G.getObjectFromGUID = function()
                return nil
            end
            _G.getAllObjects = function()
                return {}
            end
            assert.is_nil(Bridge._resolve_deck("player1"))
        end)
    end)

    -- ===================================================================
    -- Layer 2: pcall-guarded physical ops
    -- ===================================================================

    describe("shuffle_deck error survival", function()
        it("survives a shuffle that throws (does not rethrow)", function()
            State.players.player1.deck = { "A", "B", "C" }
            local bomb = make_deck("deck-bomb", {
                shuffle = function()
                    error("mock NRE")
                end,
            })
            Bridge.set_deck_object("player1", bomb)

            assert.has_no.errors(function()
                Bridge.shuffle_deck("player1")
            end)
            -- Logical state was still shuffled (count preserved)
            assert.are.equal(3, #State.players.player1.deck)
        end)
    end)

    describe("return_hand_to_deck error survival", function()
        it("continues processing remaining cards after one putObject fails", function()
            State.players.player1.hand = { "A", "B", "C" }
            State.players.player1.deck = {}

            local put_calls = 0
            local deck = make_deck("deck-r", {
                putObject = function(_self, _card)
                    put_calls = put_calls + 1
                    if put_calls == 1 then
                        error("mock NRE on first put")
                    end
                end,
            })
            Bridge.set_deck_object("player1", deck)

            local card1 = _tts_mock.make_object({
                type = "Card",
                guid = "c1",
                getName = function()
                    return "A"
                end,
            })
            local card2 = _tts_mock.make_object({
                type = "Card",
                guid = "c2",
                getName = function()
                    return "B"
                end,
            })
            local card3 = _tts_mock.make_object({
                type = "Card",
                guid = "c3",
                getName = function()
                    return "C"
                end,
            })
            local hz = _tts_mock.make_object({
                guid = Config.GUIDS.red_hand_zone,
                getObjects = function()
                    return { card1, card2, card3 }
                end,
            })

            _G.getObjectFromGUID = function(guid)
                if guid == Config.GUIDS.red_hand_zone then
                    return hz
                end
                if guid == "deck-r" then
                    return deck
                end
                return nil
            end

            assert.has_no.errors(function()
                Bridge.return_hand_to_deck("player1")
            end)
            -- All three putObject attempts should have been made
            assert.are.equal(3, put_calls)
            -- Logical state moved (hand emptied)
            assert.are.equal(0, #State.players.player1.hand)
            assert.are.equal(3, #State.players.player1.deck)
        end)
    end)

    describe("draw_card error survival", function()
        it("logical state still updates when takeObject throws", function()
            State.players.player1.deck = { "A", "B", "C" }
            local deck = make_deck("deck-d", {
                takeObject = function()
                    error("mock NRE on take")
                end,
            })
            Bridge.set_deck_object("player1", deck)

            local hz = _tts_mock.make_object({ guid = Config.GUIDS.red_hand_zone })
            _G.getObjectFromGUID = function(guid)
                if guid == Config.GUIDS.red_hand_zone then
                    return hz
                end
                if guid == "deck-d" then
                    return deck
                end
                return nil
            end

            assert.has_no.errors(function()
                Bridge.draw_card("player1")
            end)
            assert.are.equal(2, #State.players.player1.deck)
            assert.are.equal(1, #State.players.player1.hand)
            assert.are.equal("A", State.players.player1.hand[1])
        end)
    end)
end)
