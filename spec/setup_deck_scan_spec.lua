-- Tests for Setup.populate_decks_from_table CardID → CARD_ID_MAP resolution.
require("spec.tts_mock")
require("lua.config")
require("lua.state")
require("lua.events")
require("lua.phases")
require("lua.ui")
require("lua.setup")
require("lua.effects.registry")
require("lua.bridge")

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

describe("Setup.populate_decks_from_table", function()
    local make = _tts_mock.make_object
    local original_getAllObjects

    before_each(function()
        State.init()
        original_getAllObjects = _G.getAllObjects
        -- Ensure CARD_ID_MAP has the names our fake decks will reference.
        CARD_ID_MAP[99901] = "Test Unit A"
        CARD_ID_MAP[99902] = "Test Unit B"
        CARD_ID_MAP[99903] = "Test Unit C"
    end)

    after_each(function()
        _G.getAllObjects = original_getAllObjects
        CARD_ID_MAP[99901] = nil
        CARD_ID_MAP[99902] = nil
        CARD_ID_MAP[99903] = nil
        CARD_ID_MAP[77777] = nil
    end)

    it("resolves CardIDs via CARD_ID_MAP and populates logical decks", function()
        -- getGUID / getPosition / type must be set via overrides (and getGUID must
        -- be a closure) because Setup calls them via dot syntax.
        local red_deck = make({
            type = "Deck",
            guid = "reddeck",
            getGUID = function()
                return "reddeck"
            end,
            getPosition = function()
                return { x = 0, y = 1, z = -13 }
            end,
            _contained_objects = {
                { CardID = 99901, GUID = "r1", Nickname = "" },
                { CardID = 99902, GUID = "r2", Nickname = "" },
                { CardID = 99901, GUID = "r3", Nickname = "" }, -- duplicate allowed
            },
        })
        local blue_deck = make({
            type = "Deck",
            guid = "bluedeck",
            getGUID = function()
                return "bluedeck"
            end,
            getPosition = function()
                return { x = 0, y = 1, z = 13 }
            end,
            _contained_objects = {
                { CardID = 99903, GUID = "b1", Nickname = "" },
            },
        })
        _G.getAllObjects = function()
            return { red_deck, blue_deck }
        end

        Setup.populate_decks_from_table()

        assert.equals(3, #State.players.player1.deck)
        assert.equals("Test Unit A", State.players.player1.deck[1])
        assert.equals("Test Unit B", State.players.player1.deck[2])
        assert.equals("Test Unit A", State.players.player1.deck[3])
        assert.equals(1, #State.players.player2.deck)
        assert.equals("Test Unit C", State.players.player2.deck[1])
    end)

    it("falls back to nickname when CardID is unknown", function()
        local red_deck = make({
            type = "Deck",
            guid = "reddeck",
            getGUID = function()
                return "reddeck"
            end,
            getPosition = function()
                return { x = 0, y = 1, z = -13 }
            end,
            _contained_objects = {
                { CardID = 77777, GUID = "r1", Nickname = "Named Relic" },
            },
        })
        _G.getAllObjects = function()
            return { red_deck }
        end

        Setup.populate_decks_from_table()

        assert.equals("Named Relic", State.players.player1.deck[1])
    end)

    -- The scan only table.inserts (setup.lua:808, :847); it never used to
    -- reset State.players[pk].deck. Any second scan therefore DOUBLED every
    -- card already recorded -- reachable two ways in production: the retry
    -- path of commit_start_game's guarded scan, and main.lua's onLoad
    -- rehydration prompt (main.lua:77-88) firing after a normal commit.
    it("is idempotent — a repeated scan replaces the logical decks instead of appending to them", function()
        local red_deck = make({
            type = "Deck",
            guid = "reddeckIdem",
            getGUID = function()
                return "reddeckIdem"
            end,
            getPosition = function()
                return { x = 0, y = 1, z = -13 }
            end,
            _contained_objects = {
                { CardID = 99901, GUID = "ri1", Nickname = "" },
                { CardID = 99902, GUID = "ri2", Nickname = "" },
            },
        })
        local blue_deck = make({
            type = "Deck",
            guid = "bluedeckIdem",
            getGUID = function()
                return "bluedeckIdem"
            end,
            getPosition = function()
                return { x = 0, y = 1, z = 13 }
            end,
            _contained_objects = {
                { CardID = 99903, GUID = "bi1", Nickname = "" },
            },
        })
        _G.getAllObjects = function()
            return { red_deck, blue_deck }
        end

        Setup.populate_decks_from_table()
        Setup.populate_decks_from_table()

        assert.equals(2, #State.players.player1.deck)
        assert.equals("Test Unit A", State.players.player1.deck[1])
        assert.equals("Test Unit B", State.players.player1.deck[2])
        assert.equals(1, #State.players.player2.deck)
        assert.equals("Test Unit C", State.players.player2.deck[1])
    end)
end)

-- =========================================================
-- Production bug fix (sibling of the unpack_deck_box legacy-registration
-- fix): unpack_deck_box only runs for players who used a shipped seeker
-- deck box. A player who imports a deck (selects "none") never goes
-- through it, so populate_decks_from_table -- the table scan that DOES
-- run for every player -- must independently recognize legacy/seeker
-- cards, record them onto State.players[pk], and register the legacy's
-- effect. Before this fix the Card branch silently dropped them (excluded
-- from the deck but never recorded) and the Deck branch didn't classify
-- at all (shuffled them into the drawable deck).
-- =========================================================
describe("Setup.populate_decks_from_table — legacy/seeker recording (imported-deck gap)", function()
    local make = _tts_mock.make_object
    local original_getAllObjects

    before_each(function()
        State.init()
        Events.reset()
        EffectRegistry.reset()
        Bridge._card_owners = {}
        original_getAllObjects = _G.getAllObjects
        _G.CARD_DB = _G.CARD_DB or {}
    end)

    after_each(function()
        _G.getAllObjects = original_getAllObjects
    end)

    it("records a loose legacy Card as legacy_card and registers its effect for player2", function()
        CARD_ID_MAP[900101] = "Test Legacy Import"
        CARD_DB["Test Legacy Import"] = {
            card_type = "legacy",
            echo_cost = 3,
            skills = { { name = "Undying Will", level = 1 } },
        }
        -- `Fallen` is a SUBTYPE, never a faction (G5) — this fixture used to
        -- read `faction = "Fallen"` with no `subtypes`, a shape no real card
        -- has, and Undying Will's old substring gate matched it by accident.
        CARD_DB["Fallen Import Fighter"] = {
            card_type = "unit",
            rank = "basic",
            faction = "Legion of the Fallen",
            subtypes = { "Fallen" },
            skills = {},
        }
        State.add_test_unit({
            unit_id = "fallen_import1",
            card_name = "Fallen Import Fighter",
            owner = "player2",
            skills = {},
        })

        local legacy_card = make({
            type = "Card",
            guid = "legacyloose1",
            getGUID = function()
                return "legacyloose1"
            end,
            getPosition = function()
                return { x = 0, y = 1, z = 13 }
            end,
            _card_id = 900101,
        })
        _G.getAllObjects = function()
            return { legacy_card }
        end

        Setup.populate_decks_from_table()

        assert.equals("Test Legacy Import", State.players.player2.legacy_card)
        -- Assert the handler actually ran (Undying Will's retroactive Persist
        -- grant), not merely that a setter was called.
        assert.is_truthy(EffectRegistry.has_skill("fallen_import1", "Persist"))
        assert.equals(3, State.players.player2.echo)

        CARD_ID_MAP[900101] = nil
        CARD_DB["Test Legacy Import"] = nil
        CARD_DB["Fallen Import Fighter"] = nil
    end)

    it("records a loose seeker Card as seeker_card without touching the deck", function()
        CARD_ID_MAP[900102] = "Test Seeker Import"
        CARD_DB["Test Seeker Import"] = { card_type = "seeker" }

        local seeker_card = make({
            type = "Card",
            guid = "seekerloose1",
            getGUID = function()
                return "seekerloose1"
            end,
            getPosition = function()
                return { x = 0, y = 1, z = -13 }
            end,
            _card_id = 900102,
        })
        _G.getAllObjects = function()
            return { seeker_card }
        end

        Setup.populate_decks_from_table()

        assert.equals("Test Seeker Import", State.players.player1.seeker_card)
        assert.equals(0, #State.players.player1.deck)
        -- Mirrors unpack_deck_box's GUID tagging (setup.lua ~1066) so
        -- Bridge.detect_zone_card can disambiguate a duplicate-seeker import.
        assert.equals("player1", Bridge._card_owners["seekerloose1"])

        CARD_ID_MAP[900102] = nil
        CARD_DB["Test Seeker Import"] = nil
    end)

    it(
        "tags both seats' GUIDs when both import the SAME seeker loose, so detect_zone_card "
            .. "resolves the correct owner even when the card has been dragged away from its home slot",
        function()
            CARD_ID_MAP[900111] = "Test Dup Seeker Import"
            CARD_DB["Test Dup Seeker Import"] = { card_type = "seeker" }

            local p1_seeker = make({
                type = "Card",
                guid = "dupseeker_p1",
                getGUID = function()
                    return "dupseeker_p1"
                end,
                getPosition = function()
                    return { x = 20, y = 0.96, z = -9 }
                end,
                _card_id = 900111,
            })
            local p2_seeker = make({
                type = "Card",
                guid = "dupseeker_p2",
                getGUID = function()
                    return "dupseeker_p2"
                end,
                getPosition = function()
                    return { x = -20, y = 0.96, z = 9 }
                end,
                _card_id = 900111,
            })
            _G.getAllObjects = function()
                return { p1_seeker, p2_seeker }
            end

            Setup.populate_decks_from_table()

            assert.equals("player1", Bridge._card_owners["dupseeker_p1"])
            assert.equals("player2", Bridge._card_owners["dupseeker_p2"])

            -- Simulate player1's physical seeker card mid-drag, now sitting
            -- much closer to player2's seeker slot than its own. Without the
            -- GUID tag above, detect_zone_card's x-distance fallback would
            -- attribute it to player2 -- the wrong-owner bug the finding
            -- describes.
            local dragged_p1_seeker = make({
                type = "Card",
                guid = "dupseeker_p1",
                getGUID = function()
                    return "dupseeker_p1"
                end,
                getData = function()
                    return {}
                end,
                getNickname = function()
                    return "Test Dup Seeker Import"
                end,
                getPosition = function()
                    return { x = -18, y = 0.96, z = 9 }
                end,
            })
            local name, owner = Bridge.detect_zone_card(nil, dragged_p1_seeker)

            assert.equals("Test Dup Seeker Import", name)
            assert.equals("player1", owner)

            CARD_ID_MAP[900111] = nil
            CARD_DB["Test Dup Seeker Import"] = nil
        end
    )

    it(
        "keeps a legacy card found inside a Deck object in the logical deck and warns instead of registering it",
        function()
            CARD_ID_MAP[900103] = "Test Legacy In Deck"
            CARD_DB["Test Legacy In Deck"] = { card_type = "legacy", skills = {} }
            CARD_ID_MAP[99901] = "Test Unit A"

            local deck = make({
                type = "Deck",
                guid = "importeddeck1",
                getGUID = function()
                    return "importeddeck1"
                end,
                getPosition = function()
                    return { x = 0, y = 1, z = -13 }
                end,
                _contained_objects = {
                    { CardID = 99901, GUID = "u1", Nickname = "" },
                    { CardID = 900103, GUID = "l1", Nickname = "" },
                },
            })
            _G.getAllObjects = function()
                return { deck }
            end

            local printed = {}
            local original_printToAll = _G.printToAll
            _G.printToAll = function(msg, color)
                table.insert(printed, msg)
                return original_printToAll(msg, color)
            end

            Setup.populate_decks_from_table()

            _G.printToAll = original_printToAll

            -- Logical deck (30) must stay identical to the physical deck (32):
            -- the card was never physically extracted, so it must not be
            -- dropped from the logical deck either.
            assert.equals(2, #State.players.player1.deck)
            assert.equals("Test Unit A", State.players.player1.deck[1])
            assert.equals("Test Legacy In Deck", State.players.player1.deck[2])
            -- Not recorded/registered -- this card never reached its asset slot.
            assert.is_nil(State.players.player1.legacy_card)

            local warned = false
            for _, msg in ipairs(printed) do
                if msg:find("Test Legacy In Deck", 1, true) and msg:find("player1", 1, true) then
                    warned = true
                end
            end
            assert.is_true(warned, "expected a warning naming the card and the player")

            CARD_ID_MAP[900103] = nil
            CARD_DB["Test Legacy In Deck"] = nil
            CARD_ID_MAP[99901] = nil
        end
    )

    -- Twin of the legacy case above. Without this, a partial revert that
    -- re-excludes ONLY seekers from the Deck branch passes the whole suite:
    -- every other deck-contained assertion uses card_type "legacy". The
    -- regression that would ship is the original one — a seeker recorded and
    -- tagged while still physically buried in the deck, leaving the logical
    -- deck one card shorter than the physical Deck and silently shifting every
    -- later _draw_card name.
    it(
        "keeps a seeker card found inside a Deck object in the logical deck and warns instead of recording it",
        function()
            CARD_ID_MAP[900105] = "Test Seeker In Deck"
            CARD_DB["Test Seeker In Deck"] = { card_type = "seeker", skills = {} }
            CARD_ID_MAP[99902] = "Test Unit B"

            local deck = make({
                type = "Deck",
                guid = "importeddeck2",
                getGUID = function()
                    return "importeddeck2"
                end,
                getPosition = function()
                    return { x = 0, y = 1, z = -13 }
                end,
                _contained_objects = {
                    { CardID = 99902, GUID = "u2", Nickname = "" },
                    { CardID = 900105, GUID = "s1", Nickname = "" },
                },
            })
            _G.getAllObjects = function()
                return { deck }
            end

            local printed = {}
            local original_printToAll = _G.printToAll
            _G.printToAll = function(msg, color)
                table.insert(printed, msg)
                return original_printToAll(msg, color)
            end

            Setup.populate_decks_from_table()

            _G.printToAll = original_printToAll

            assert.equals(2, #State.players.player1.deck)
            assert.equals("Test Unit B", State.players.player1.deck[1])
            assert.equals("Test Seeker In Deck", State.players.player1.deck[2])
            assert.is_nil(State.players.player1.seeker_card)

            local warned = false
            for _, msg in ipairs(printed) do
                if msg:find("Test Seeker In Deck", 1, true) and msg:find("player1", 1, true) then
                    warned = true
                end
            end
            assert.is_true(warned, "expected a warning naming the seeker card and the player")

            CARD_ID_MAP[900105] = nil
            CARD_DB["Test Seeker In Deck"] = nil
            CARD_ID_MAP[99902] = nil
        end
    )

    it("does not overwrite an existing legacy_card already set by unpack_deck_box", function()
        CARD_ID_MAP[900104] = "Test Legacy Mismatch"
        CARD_DB["Test Legacy Mismatch"] = { card_type = "legacy", skills = {} }
        State.players.player1.legacy_card = "Already Set Legacy"
        State.players.player1.echo = 5

        local legacy_card = make({
            type = "Card",
            guid = "legacyloose2",
            getGUID = function()
                return "legacyloose2"
            end,
            getPosition = function()
                return { x = 0, y = 1, z = -13 }
            end,
            _card_id = 900104,
        })
        _G.getAllObjects = function()
            return { legacy_card }
        end

        Setup.populate_decks_from_table()

        assert.equals("Already Set Legacy", State.players.player1.legacy_card)
        -- Echo must not be re-applied for a player whose legacy was already set.
        assert.equals(5, State.players.player1.echo)

        CARD_ID_MAP[900104] = nil
        CARD_DB["Test Legacy Mismatch"] = nil
    end)

    it("registers the legacy independently for both players when both import the same legacy card", function()
        CARD_ID_MAP[900105] = "Test Shared Legacy"
        CARD_DB["Test Shared Legacy"] = {
            card_type = "legacy",
            skills = { { name = "Undying Will", level = 1 } },
        }
        -- Fallen is a SUBTYPE, not a faction (G5) — see the note above.
        CARD_DB["Fallen Shared A"] = {
            card_type = "unit",
            rank = "basic",
            faction = "Legion of the Fallen",
            subtypes = { "Fallen" },
            skills = {},
        }
        CARD_DB["Fallen Shared B"] = {
            card_type = "unit",
            rank = "basic",
            faction = "Legion of the Fallen",
            subtypes = { "Fallen" },
            skills = {},
        }
        State.add_test_unit({ unit_id = "fallenA", card_name = "Fallen Shared A", owner = "player1", skills = {} })
        State.add_test_unit({ unit_id = "fallenB", card_name = "Fallen Shared B", owner = "player2", skills = {} })

        local red_legacy = make({
            type = "Card",
            guid = "sharedlegacy_red",
            getGUID = function()
                return "sharedlegacy_red"
            end,
            getPosition = function()
                return { x = 0, y = 1, z = -13 }
            end,
            _card_id = 900105,
        })
        local blue_legacy = make({
            type = "Card",
            guid = "sharedlegacy_blue",
            getGUID = function()
                return "sharedlegacy_blue"
            end,
            getPosition = function()
                return { x = 0, y = 1, z = 13 }
            end,
            _card_id = 900105,
        })
        _G.getAllObjects = function()
            return { red_legacy, blue_legacy }
        end

        Setup.populate_decks_from_table()

        assert.equals("Test Shared Legacy", State.players.player1.legacy_card)
        assert.equals("Test Shared Legacy", State.players.player2.legacy_card)
        assert.is_truthy(EffectRegistry.has_skill("fallenA", "Persist"))
        assert.is_truthy(EffectRegistry.has_skill("fallenB", "Persist"))

        CARD_ID_MAP[900105] = nil
        CARD_DB["Test Shared Legacy"] = nil
        CARD_DB["Fallen Shared A"] = nil
        CARD_DB["Fallen Shared B"] = nil
    end)

    it("does not abort populate_decks_from_table when register_legacy throws", function()
        CARD_ID_MAP[900106] = "Test Legacy Throws"
        CARD_DB["Test Legacy Throws"] = { card_type = "legacy", skills = {} }

        local original_register_legacy = EffectRegistry.register_legacy
        EffectRegistry.register_legacy = function()
            error("boom: simulated register_legacy failure")
        end

        local legacy_card = make({
            type = "Card",
            guid = "legacythrow1",
            getGUID = function()
                return "legacythrow1"
            end,
            getPosition = function()
                return { x = 0, y = 1, z = -13 }
            end,
            _card_id = 900106,
        })
        _G.getAllObjects = function()
            return { legacy_card }
        end

        local ok, err = pcall(function()
            Setup.populate_decks_from_table()
        end)
        EffectRegistry.register_legacy = original_register_legacy

        assert.is_true(ok, "populate_decks_from_table must not raise when register_legacy throws: " .. tostring(err))
        assert.equals("Test Legacy Throws", State.players.player1.legacy_card)

        CARD_ID_MAP[900106] = nil
        CARD_DB["Test Legacy Throws"] = nil
    end)

    it("does not abort populate_decks_from_table when UI_Engine.update throws", function()
        -- UI_Engine.update() runs right after the echo assignment, on the
        -- same commit_start_game -> Phases.start_game() critical path as
        -- register_legacy above. It must be guarded too: a throw here would
        -- abort the scan for every remaining table object one statement
        -- after the pcall meant to prevent exactly that.
        CARD_ID_MAP[900107] = "Test Legacy UI Throws"
        CARD_DB["Test Legacy UI Throws"] = { card_type = "legacy", echo_cost = 4, skills = {} }
        CARD_ID_MAP[99901] = "Test Unit A"

        local original_update = UI_Engine.update
        UI_Engine.update = function()
            error("boom: simulated UI_Engine.update failure")
        end

        local legacy_card = make({
            type = "Card",
            guid = "legacyuithrow1",
            getGUID = function()
                return "legacyuithrow1"
            end,
            getPosition = function()
                return { x = 0, y = 1, z = -13 }
            end,
            _card_id = 900107,
        })
        -- A second object scanned after the legacy card proves the scan
        -- kept running instead of aborting mid-loop.
        local trailing_card = make({
            type = "Card",
            guid = "trailing1",
            getGUID = function()
                return "trailing1"
            end,
            getPosition = function()
                return { x = 5, y = 1, z = -13 }
            end,
            _card_id = 99901,
        })
        _G.getAllObjects = function()
            return { legacy_card, trailing_card }
        end

        local ok, err = pcall(function()
            Setup.populate_decks_from_table()
        end)
        UI_Engine.update = original_update

        assert.is_true(ok, "populate_decks_from_table must not raise when UI_Engine.update throws: " .. tostring(err))
        assert.equals("Test Legacy UI Throws", State.players.player1.legacy_card)
        assert.equals(4, State.players.player1.echo)
        assert.equals(1, #State.players.player1.deck)
        assert.equals("Test Unit A", State.players.player1.deck[1])

        CARD_ID_MAP[900107] = nil
        CARD_DB["Test Legacy UI Throws"] = nil
        CARD_ID_MAP[99901] = nil
    end)
end)
