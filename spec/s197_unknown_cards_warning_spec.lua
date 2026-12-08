-- A deck with cards the engine does not know (2026-12-07).
--
-- The official deck builder offers cards the engine has no row for (the two
-- Seeker decks of November 2026). Such a deck imports and the game used to
-- start with no word about it. The deck scan now names those cards per seat.
-- The cards stay in the deck: the physical deck holds them, and the logical
-- and physical counts must not diverge.
require("spec.tts_mock")
require("lua.config")
require("lua.state")
require("lua.events")
require("lua.cards")
require("lua.card_id_map")
require("lua.card_id_map_overrides")
require("lua.phases")
require("lua.ui")
require("lua.setup")

-- S224: after Jonru's Mastercraft (stage 12) no card of the two Seeker decks is unsupported, so the tests name two
-- SYNTHETIC ids, mapped here to names CARD_DB does not carry (the plan's checklist, docs/dev/jonru_deck_plan.md).
local SYN_A, SYN_B = 99224, 99225
local SYN_A_NAME, SYN_B_NAME = "S224 Synthetic Spell", "S224 Synthetic Unit"

before_each(function()
    _tts_mock.snapshot()
    CARD_ID_MAP[SYN_A] = SYN_A_NAME
    CARD_ID_MAP[SYN_B] = SYN_B_NAME
end)

after_each(function()
    CARD_ID_MAP[SYN_A] = nil
    CARD_ID_MAP[SYN_B] = nil
    _tts_mock.restore()
end)

describe("Setup.populate_decks_from_table names cards the engine does not know", function()
    local make = _tts_mock.make_object
    local lines
    local broadcasts

    ---An imported Deck: cards carry their names as nicknames and ids that are
    ---in no map.
    ---@param guid string
    ---@param names string[]
    ---@param z number
    local function deck(guid, names, z)
        local contained = {}
        for i, n in ipairs(names) do
            table.insert(contained, { CardID = 7770000 + i * 100, GUID = guid .. i, Nickname = n })
        end
        return make({
            type = "Deck",
            guid = guid,
            getGUID = function()
                return guid
            end,
            getName = function()
                return "Main Deck"
            end,
            getPosition = function()
                return { x = 0, y = 1, z = z }
            end,
            _contained_objects = contained,
        })
    end

    before_each(function()
        State.init()
        lines = {}
        broadcasts = {}
        _G.printToAll = function(msg)
            table.insert(lines, tostring(msg))
        end
        _G.broadcastToAll = function(msg)
            table.insert(broadcasts, tostring(msg))
        end
        _G.Bridge = { set_deck_object = function() end }
    end)

    ---@param needle string
    ---@return string[]
    local function lines_with(needle)
        local out = {}
        for _, l in ipairs(lines) do
            if l:find(needle, 1, true) then
                table.insert(out, l)
            end
        end
        return out
    end

    it("the fixture's known cards are real rows and its unknown ones are not", function()
        assert.is_truthy(CARD_DB["Valorous Command"])
        assert.is_truthy(CARD_DB["Cabra Mauler"])
        assert.is_nil(CARD_DB["S197 Unknown Unit"])
        assert.is_nil(CARD_DB["S197 Unknown Item"])
    end)

    it("names each unknown card once with its count, for the seat that holds it", function()
        local red = deck("redD", {
            "Valorous Command",
            "S197 Unknown Unit",
            "Cabra Mauler",
            "S197 Unknown Unit",
            "S197 Unknown Item",
        }, -13)
        local blue = deck("blueD", { "Valorous Command", "Cabra Mauler" }, 13)
        _G.getAllObjects = function()
            return { red, blue }
        end

        Setup.populate_decks_from_table()

        local hits = lines_with("does not support yet")
        assert.are.equal(1, #hits, "one line, for the one seat with unknown cards")
        assert.is_truthy(hits[1]:find("Red", 1, true))
        assert.is_nil(hits[1]:find("Blue", 1, true))
        assert.is_truthy(hits[1]:find("3 cards", 1, true))
        assert.is_truthy(hits[1]:find("S197 Unknown Unit x2", 1, true))
        assert.is_truthy(hits[1]:find("S197 Unknown Item", 1, true))
        assert.is_nil(hits[1]:find("S197 Unknown Item x", 1, true), "a single copy carries no count")
        assert.is_nil(hits[1]:find("Valorous Command", 1, true))
        assert.is_nil(hits[1]:find("Cabra Mauler", 1, true))
    end)

    it("names Blue when the unknown cards are Blue's", function()
        local red = deck("redD", { "Valorous Command" }, -13)
        local blue = deck("blueD", { "S197 Unknown Unit" }, 13)
        _G.getAllObjects = function()
            return { red, blue }
        end

        Setup.populate_decks_from_table()

        local hits = lines_with("does not support yet")
        assert.are.equal(1, #hits)
        assert.is_truthy(hits[1]:find("Blue", 1, true))
        assert.is_nil(hits[1]:find("Red", 1, true))
        assert.is_truthy(hits[1]:find("1 card ", 1, true))
    end)

    it("says nothing when every card is known", function()
        local red = deck("redD", { "Valorous Command", "Cabra Mauler" }, -13)
        local blue = deck("blueD", { "Valorous Command" }, 13)
        _G.getAllObjects = function()
            return { red, blue }
        end

        Setup.populate_decks_from_table()

        assert.are.equal(0, #lines_with("does not support yet"))
        assert.are.equal(0, #broadcasts)
    end)

    it("counts cards with no name instead of printing an empty name", function()
        local red = deck("redD", { "Valorous Command", "", "" }, -13)
        local blue = deck("blueD", { "Valorous Command" }, 13)
        _G.getAllObjects = function()
            return { red, blue }
        end

        Setup.populate_decks_from_table()

        local hits = lines_with("does not support yet")
        assert.are.equal(1, #hits)
        assert.is_truthy(hits[1]:find("2 cards", 1, true))
        assert.is_truthy(hits[1]:find("2 with no name", 1, true))
    end)

    it("names the cards of the Nar'Tak bag, which carry ids and no nicknames", function()
        -- Data for these cards is in data/card_database.json marked unsupported,
        -- so gen_card_db.py keeps them out of CARD_DB; their ids are mapped.
        -- S201: Nar'Tak Bluebane (18900) is supported now; Guise of the Videre (19000), its legacy, is not.
        -- S202: Anga Pummeler (19100) is supported now; the test names Warana (19400), still unsupported.
        -- S207: Guise of the Videre is supported now; the test names Mad Jonru's legacy, Malwat Cauldron (92825).
        -- S208: Warana is supported now; the test names For Hate's Sake (18800), still unsupported.
        -- S209: For Hate's Sake is supported now (every Nar'Tak card is); the test names Mad Jonru's Lobotomy
        -- (92800 / 92801), still unsupported. S217: Malwat Cauldron is supported now; the test names
        -- Expropriate (92821). S222: Lobotomy (92800 / 92801) is supported now; the "x2" card is Expropriate
        -- (two copies of 92821) and the single one Jonru's Mastercraft (92802), both still unsupported.
        -- S224: both are supported now (every card of the two decks is); the "x2" card and the single one are the
        -- synthetic ids (SYN_A, SYN_B above), beside the real ids of the bag, now all supported.
        assert.is_table(CARD_DB["Warana"])
        assert.is_table(CARD_DB["For Hate's Sake"])
        assert.is_table(CARD_DB["Lobotomy"])
        assert.is_table(CARD_DB["Expropriate"])
        assert.is_table(CARD_DB["Jonru's Mastercraft"])
        assert.is_nil(CARD_DB[SYN_A_NAME])
        assert.is_nil(CARD_DB[SYN_B_NAME])
        assert.is_table(CARD_DB["Malwat Cauldron"])
        assert.are.equal("For Hate's Sake", CARD_ID_MAP[18800])
        assert.are.equal("Lobotomy", CARD_ID_MAP[92800])
        assert.are.equal("Jonru's Mastercraft", CARD_ID_MAP[92802])
        assert.are.equal("Expropriate", CARD_ID_MAP[92821])
        assert.is_table(CARD_DB["Nar'Tak Bluebane"])
        assert.is_table(CARD_DB["Guise of the Videre"])
        local contained = {
            { CardID = SYN_A, GUID = "b1", Nickname = "" },
            { CardID = SYN_A, GUID = "b2", Nickname = "" },
            { CardID = 18800, GUID = "b5", Nickname = "" },
            { CardID = 19400, GUID = "b4", Nickname = "" },
            { CardID = SYN_B, GUID = "b3", Nickname = "" },
            { CardID = 92800, GUID = "b6", Nickname = "" },
            { CardID = 92821, GUID = "b7", Nickname = "" },
            { CardID = 92802, GUID = "b8", Nickname = "" },
        }
        local red = make({
            type = "Deck",
            guid = "bagD",
            getGUID = function()
                return "bagD"
            end,
            getName = function()
                return ""
            end,
            getPosition = function()
                return { x = 0, y = 1, z = -13 }
            end,
            _contained_objects = contained,
        })
        _G.getAllObjects = function()
            return { red }
        end

        Setup.populate_decks_from_table()

        local hits = lines_with("does not support yet")
        assert.are.equal(1, #hits)
        assert.is_truthy(hits[1]:find(SYN_A_NAME .. " x2", 1, true))
        assert.is_nil(hits[1]:find("Warana", 1, true), "a supported card is not named")
        assert.is_nil(hits[1]:find("For Hate's Sake", 1, true), "a supported card is not named")
        assert.is_nil(hits[1]:find("Lobotomy", 1, true), "a supported card is not named")
        assert.is_truthy(hits[1]:find(SYN_B_NAME, 1, true))
        assert.is_nil(hits[1]:find("Expropriate", 1, true), "a supported card is not named")
        assert.is_nil(hits[1]:find("Jonru's Mastercraft", 1, true), "a supported card is not named")
        assert.is_nil(hits[1]:find("Malwat Cauldron", 1, true), "a supported card is not named")
        assert.is_nil(hits[1]:find("with no name", 1, true))
    end)

    it("keeps the unknown cards in the logical deck", function()
        local red = deck("redD", { "Valorous Command", "S197 Unknown Unit", "S197 Unknown Unit" }, -13)
        local blue = deck("blueD", { "Valorous Command" }, 13)
        _G.getAllObjects = function()
            return { red, blue }
        end

        Setup.populate_decks_from_table()

        assert.are.same({ "Valorous Command", "S197 Unknown Unit", "S197 Unknown Unit" }, State.players.player1.deck)
    end)

    it("also puts one short notice on screen, naming the seat", function()
        local red = deck("redD", { "S197 Unknown Unit" }, -13)
        local blue = deck("blueD", { "S197 Unknown Item" }, 13)
        _G.getAllObjects = function()
            return { red, blue }
        end

        Setup.populate_decks_from_table()

        assert.are.equal(2, #broadcasts)
        assert.is_truthy(broadcasts[1]:find("Red", 1, true))
        assert.is_truthy(broadcasts[2]:find("Blue", 1, true))
    end)

    -- S201 fix round (F3): a seat whose legacy the engine does not know starts with 0 echo (starting echo is the
    -- legacy's echo_cost, Setup's _record_asset_card). An unknown card carries no card type, so the engine cannot
    -- tell which unknown card was the legacy; it says so when the seat ends the scan with no legacy and unknown cards.
    it("a seat with unknown cards and no legacy is told it starts with 0 echo", function()
        local red = deck("redD", { "Valorous Command", "S197 Unknown Unit" }, -13)
        local blue = deck("blueD", { "Valorous Command" }, 13)
        _G.getAllObjects = function()
            return { red, blue }
        end

        Setup.populate_decks_from_table()

        local hits = lines_with("does not support yet")
        assert.are.equal(1, #hits)
        assert.is_truthy(hits[1]:find("Red has no supported legacy, so Red starts with 0 echo.", 1, true), hits[1])
        assert.are.equal(1, #lines_with("starts with 0 echo"), "said once, on Red's line")
    end)

    it("a seat with unknown cards and a recorded legacy is not told about echo", function()
        local red = deck("redD", { "Valorous Command", "S197 Unknown Unit" }, -13)
        _G.getAllObjects = function()
            return { red }
        end
        State.players.player1.legacy_card = "Ihreniv"
        State.players.player1.echo = CARD_DB["Ihreniv"].echo_cost

        Setup.populate_decks_from_table()

        assert.are.equal(1, #lines_with("does not support yet"))
        assert.are.equal(0, #lines_with("0 echo"))
    end)

    it("a seat with no legacy but no unknown card either gets no echo line", function()
        local red = deck("redD", { "Valorous Command" }, -13)
        _G.getAllObjects = function()
            return { red }
        end

        Setup.populate_decks_from_table()

        assert.are.equal(0, #lines_with("0 echo"))
    end)

    it("a known legacy left inside the deck is not called unsupported", function()
        -- The deck-contained warning (_warn_deck_contained_asset_card) covers it; "no supported legacy" would be false.
        local red = deck("redD", { "Ihreniv", "S197 Unknown Unit" }, -13)
        _G.getAllObjects = function()
            return { red }
        end

        Setup.populate_decks_from_table()

        assert.are.equal(1, #lines_with("does not support yet"))
        assert.are.equal(0, #lines_with("no supported legacy"))
        assert.are.equal(1, #lines_with("instead of on its legacy asset slot"))
    end)

    ---A bag deck of the given CardIDs (no nicknames), at Red's side.
    local function bag(ids)
        local contained = {}
        for i, cid in ipairs(ids) do
            contained[i] = { CardID = cid, GUID = "g" .. i, Nickname = "" }
        end
        return make({
            type = "Deck",
            guid = "bagD",
            getGUID = function()
                return "bagD"
            end,
            getName = function()
                return ""
            end,
            getPosition = function()
                return { x = 0, y = 1, z = -13 }
            end,
            _contained_objects = contained,
        })
    end

    -- S207: Guise of the Videre (19000) is supported now, so the Nar'Tak bag has no unknown legacy: no 0-echo line.
    -- Left inside the deck it is the deck-contained legacy (the asset slot records it, with its 20 echo).
    it("the Nar'Tak bag's legacy is supported now: no 'no supported legacy' line", function()
        local red = bag({ 18900, 19000, 19100 })
        _G.getAllObjects = function()
            return { red }
        end

        Setup.populate_decks_from_table()

        assert.are.equal(20, CARD_DB["Guise of the Videre"].echo_cost)
        assert.are.equal(0, #lines_with("no supported legacy"))
        assert.are.equal(0, #lines_with("does not support yet"))
        assert.are.equal(1, #lines_with("instead of on its legacy asset slot"))
    end)

    it("a bag with an unknown card and no legacy: Red is told it starts with 0 echo", function()
        -- S212: Corpseleech (92826) is supported now; the second card is Lobotomy (92800), still unsupported.
        -- S217: Malwat Cauldron (92825) is supported now, so the bag holds no legacy at all (the warning cannot tell
        -- an unknown legacy from any other unknown card: it speaks when the seat has none).
        -- S222: Lobotomy is supported now; the unknown card is Expropriate (92821).
        -- S224: Expropriate is supported now; the unknown card is the synthetic SYN_A.
        local red = bag({ SYN_A })
        _G.getAllObjects = function()
            return { red }
        end

        Setup.populate_decks_from_table()

        assert.is_nil(State.players.player1.legacy_card)
        assert.are.equal(0, State.players.player1.echo)
        assert.are.equal(1, #lines_with("Red has no supported legacy, so Red starts with 0 echo."))
    end)

    it("Mad Jonru's bag's legacy is supported now (S217): no 'no supported legacy' line", function()
        local red = bag({ 92825, SYN_A })
        _G.getAllObjects = function()
            return { red }
        end

        Setup.populate_decks_from_table()

        assert.are.equal(20, CARD_DB["Malwat Cauldron"].echo_cost)
        assert.are.equal(0, #lines_with("no supported legacy"))
        assert.are.equal(1, #lines_with("does not support yet"), "the synthetic card is (S224: Expropriate is not)")
    end)

    it("does not fail when the card database is not loaded", function()
        local saved = CARD_DB
        _G.CARD_DB = nil
        local red = deck("redD", { "S197 Unknown Unit" }, -13)
        _G.getAllObjects = function()
            return { red }
        end

        local ok = pcall(Setup.populate_decks_from_table)
        _G.CARD_DB = saved

        assert.is_true(ok)
        assert.are.equal(0, #lines_with("does not support yet"))
    end)
end)
