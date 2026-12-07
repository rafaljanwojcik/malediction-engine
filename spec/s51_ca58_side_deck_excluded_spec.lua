-- S51 CA-58: the Deck Importer's "Side Deck" is excluded from the main deck.
--
-- The importer drops a Side Deck at (+-17, 0.77, +-17) -- inside the seat's
-- z-half -- so populate_decks_from_table used to merge it into the logical main
-- deck, and, when getAllObjects() listed it first, make it the seat's PRIMARY
-- deck via Bridge.set_deck_object.
require("spec.tts_mock")
require("lua.config")
require("lua.state")
require("lua.events")
require("lua.phases")
require("lua.ui")
require("lua.setup")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S51 CA-58 Setup.populate_decks_from_table skips the importer Side Deck", function()
    local make = _tts_mock.make_object
    local MAIN_ID = 99951
    local SIDE_ID = 99952
    local lines
    local primary

    ---@param guid string
    ---@param name string
    ---@param card_id number
    ---@param n number
    ---@param z number
    ---@param x number|nil defaults to 17 (Red's importer column)
    local function deck(guid, name, card_id, n, z, x)
        local contained = {}
        for i = 1, n do
            table.insert(contained, { CardID = card_id, GUID = guid .. i, Nickname = "" })
        end
        return make({
            type = "Deck",
            guid = guid,
            getGUID = function()
                return guid
            end,
            getName = function()
                return name
            end,
            getPosition = function()
                return { x = x or 17, y = 0.77, z = z }
            end,
            _contained_objects = contained,
        })
    end

    ---A loose Card -- what the importer leaves when a deck list has ONE card:
    ---spawnObject never merges it into a Deck, so renameDeck (Deck-only) skips it.
    ---@param guid string
    ---@param name string
    ---@param card_id number
    ---@param x number
    ---@param z number
    local function card(guid, name, card_id, x, z)
        return make({
            type = "Card",
            guid = guid,
            getGUID = function()
                return guid
            end,
            getName = function()
                return name
            end,
            getPosition = function()
                return { x = x, y = 0.77, z = z }
            end,
            _card_id = card_id,
        })
    end

    before_each(function()
        State.init()
        CARD_ID_MAP[MAIN_ID] = "S51 Main Card"
        CARD_ID_MAP[SIDE_ID] = "S51 Side Card"
        lines = {}
        _G.printToAll = function(msg, color)
            table.insert(lines, { msg = tostring(msg), color = color })
        end
        primary = {}
        _G.Bridge = {
            set_deck_object = function(pk, obj)
                primary[pk] = obj.getGUID()
            end,
        }
    end)

    after_each(function()
        CARD_ID_MAP[MAIN_ID] = nil
        CARD_ID_MAP[SIDE_ID] = nil
    end)

    ---@param needle string
    ---@return table[]
    local function lines_with(needle)
        local out = {}
        for _, l in ipairs(lines) do
            if l.msg:find(needle, 1, true) then
                table.insert(out, l)
            end
        end
        return out
    end

    it("merges none of the Side Deck's cards into the logical deck", function()
        local main = deck("mainD", "Main Deck", MAIN_ID, 30, -13)
        local side = deck("sideD", "Side Deck", SIDE_ID, 5, -17)
        _G.getAllObjects = function()
            return { main, side }
        end

        Setup.populate_decks_from_table()

        assert.are.equal(30, #State.players.player1.deck)
        for _, n in ipairs(State.players.player1.deck) do
            assert.are.equal("S51 Main Card", n)
        end
        assert.are.equal("mainD", primary.player1)
    end)

    it("keeps the Main Deck as the PRIMARY deck when the Side Deck is listed first", function()
        local main = deck("mainD", "Main Deck", MAIN_ID, 30, -13)
        local side = deck("sideD", "Side Deck", SIDE_ID, 5, -17)
        _G.getAllObjects = function()
            return { side, main }
        end

        Setup.populate_decks_from_table()

        assert.are.equal("mainD", primary.player1, "the Side Deck became the seat's primary deck")
        assert.are.equal(30, #State.players.player1.deck)
    end)

    it("reports the skipped Side Deck in exactly one amber line naming the seat and its count", function()
        local main = deck("mainD", "Main Deck", MAIN_ID, 30, -13)
        local side = deck("sideD", "Side Deck", SIDE_ID, 5, -17)
        _G.getAllObjects = function()
            return { side, main }
        end

        Setup.populate_decks_from_table()

        local hits = lines_with("Side Deck")
        assert.are.equal(1, #hits, "expected exactly one Side Deck line per scan")
        assert.is_truthy(hits[1].msg:find("player1", 1, true), "the line must name the seat")
        assert.is_truthy(hits[1].msg:find("(5 cards)", 1, true), "the line must name the card count")
        assert.are.same({ 1, 0.6, 0.2 }, hits[1].color)
    end)

    it("a seat with no Side Deck prints nothing new and scans as before", function()
        local main = deck("mainD", "Main Deck", MAIN_ID, 30, 13)
        _G.getAllObjects = function()
            return { main }
        end

        Setup.populate_decks_from_table()

        assert.are.equal(30, #State.players.player2.deck)
        assert.are.equal("mainD", primary.player2)
        assert.are.equal(0, #lines_with("Side Deck"))
    end)

    -- F9: the Blue mirror. Blue's importer (deck_spawner_script.lua:85/:93)
    -- spawns the Main Deck at (-17, 1.05, 13) and the Side Deck at (-17, 0.77, 17).
    it("skips player2's Side Deck at (-17, 0.77, 17) and names player2", function()
        local main = deck("mainB", "Main Deck", MAIN_ID, 30, 13, -17)
        local side = deck("sideB", "Side Deck", SIDE_ID, 5, 17, -17)
        _G.getAllObjects = function()
            return { side, main }
        end

        Setup.populate_decks_from_table()

        assert.are.equal(30, #State.players.player2.deck)
        assert.are.equal("mainB", primary.player2)
        assert.are.equal(0, #State.players.player1.deck)
        local hits = lines_with("Side Deck")
        assert.are.equal(1, #hits)
        assert.is_truthy(hits[1].msg:find("player2", 1, true), "the line must name player2")
        assert.is_falsy(hits[1].msg:find("player1", 1, true), "the line must not name player1")
        assert.is_truthy(hits[1].msg:find("(5 cards)", 1, true))
    end)

    -- F7: a ONE-card sideboard is a loose Card the Deck-only rename never names.
    it("skips a one-card sideboard left as a loose Card on player1's sideboard spot", function()
        local main = deck("mainD", "Main Deck", MAIN_ID, 30, -13)
        local lone = card("sideC", "S51 Side Card", SIDE_ID, 17, -17)
        _G.getAllObjects = function()
            return { lone, main }
        end

        Setup.populate_decks_from_table()

        assert.are.equal(30, #State.players.player1.deck, "the loose sideboard card merged into the main deck")
        for _, n in ipairs(State.players.player1.deck) do
            assert.are.equal("S51 Main Card", n)
        end
        assert.are.equal("mainD", primary.player1)
        local hits = lines_with("Side Deck")
        assert.are.equal(1, #hits, "expected exactly one Side Deck line")
        assert.is_truthy(hits[1].msg:find("player1", 1, true))
        assert.is_truthy(hits[1].msg:find("(1 cards)", 1, true), "the line must count the one card")
        assert.are.same({ 1, 0.6, 0.2 }, hits[1].color)
    end)

    -- Stage2 cover: the SIDEBOARD_RADIUS tolerance -- a one-card sideboard
    -- left 0.5 units off the exact spot (well inside the 1.5 radius,
    -- setup.lua SIDEBOARD_SPOT/SIDEBOARD_RADIUS) is still skipped.
    it("skips a one-card sideboard left 0.5 units off player1's sideboard spot", function()
        local main = deck("mainD", "Main Deck", MAIN_ID, 30, -13)
        local lone = card("sideC3", "S51 Side Card", SIDE_ID, 17.5, -17)
        _G.getAllObjects = function()
            return { lone, main }
        end

        Setup.populate_decks_from_table()

        assert.are.equal(30, #State.players.player1.deck, "the loose sideboard card merged into the main deck")
        for _, n in ipairs(State.players.player1.deck) do
            assert.are.equal("S51 Main Card", n)
        end
        assert.are.equal("mainD", primary.player1)
        local hits = lines_with("Side Deck")
        assert.are.equal(1, #hits, "expected exactly one Side Deck line")
        assert.is_truthy(hits[1].msg:find("player1", 1, true))
        assert.is_truthy(hits[1].msg:find("(1 cards)", 1, true), "the line must count the one card")
        assert.are.same({ 1, 0.6, 0.2 }, hits[1].color)
    end)

    it("skips a one-card sideboard on player2's mirrored spot (-17, 17)", function()
        local main = deck("mainB", "Main Deck", MAIN_ID, 30, 13, -17)
        local lone = card("sideC2", "S51 Side Card", SIDE_ID, -17, 17)
        _G.getAllObjects = function()
            return { main, lone }
        end

        Setup.populate_decks_from_table()

        assert.are.equal(30, #State.players.player2.deck)
        local hits = lines_with("Side Deck")
        assert.are.equal(1, #hits)
        assert.is_truthy(hits[1].msg:find("player2", 1, true))
    end)

    it("still merges a loose Card that is NOT on the sideboard spot", function()
        local main = deck("mainD", "Main Deck", MAIN_ID, 30, -13)
        -- 2 units from the sideboard spot: outside the 1.5 radius.
        local stray = card("stray", "S51 Side Card", SIDE_ID, 17, -15)
        -- Player2's sideboard spot mirrored into player1's half is NOT player1's spot.
        local wrong_side = card("wrongX", "S51 Side Card", SIDE_ID, -17, -17)
        _G.getAllObjects = function()
            return { main, stray, wrong_side }
        end

        Setup.populate_decks_from_table()

        assert.are.equal(32, #State.players.player1.deck)
        assert.are.equal(0, #lines_with("Side Deck"))
    end)

    -- F8: a seat whose ONLY Deck is named "Side Deck" must not end empty.
    it("uses the Side Deck as the main deck when it is the seat's only Deck", function()
        local side = deck("sideOnly", "Side Deck", SIDE_ID, 30, -17)
        _G.getAllObjects = function()
            return { side }
        end

        Setup.populate_decks_from_table()

        assert.are.equal(30, #State.players.player1.deck, "the seat ended with an empty logical deck")
        assert.are.equal("sideOnly", primary.player1)
        local hits = lines_with("Side Deck")
        assert.are.equal(1, #hits, "expected exactly one Side Deck line")
        assert.is_truthy(hits[1].msg:find("player1", 1, true))
        assert.is_truthy(hits[1].msg:find("used as", 1, true), "the line must say the Side Deck was used")
        assert.are.same({ 1, 0.6, 0.2 }, hits[1].color)
    end)

    -- 2026-12-07: the importer names its piles by a Physics.cast a fixed number
    -- of frames after spawning. Measured live with two decks from the new deck
    -- builder (malediction.gg/play-network): the casts ran before the cards had
    -- merged into Decks, both piles kept an empty name, and the scan gave each
    -- seat 37 cards (30 + a 7-card sideboard). The same rename run by hand a
    -- minute later named both. So a Deck on the seat's sideboard spot is the
    -- sideboard whatever its name.
    it("skips an UNNAMED sideboard Deck on player1's sideboard spot (the importer's rename ran too early)", function()
        local main = deck("mainD", "", MAIN_ID, 30, -13)
        local side = deck("sideD", "", SIDE_ID, 7, -17)
        _G.getAllObjects = function()
            return { side, main }
        end

        Setup.populate_decks_from_table()

        assert.are.equal(30, #State.players.player1.deck, "the unnamed sideboard merged into the main deck")
        for _, n in ipairs(State.players.player1.deck) do
            assert.are.equal("S51 Main Card", n)
        end
        assert.are.equal("mainD", primary.player1, "the unnamed sideboard became the seat's primary deck")
        local hits = lines_with("Side Deck")
        assert.are.equal(1, #hits, "expected exactly one Side Deck line")
        assert.is_truthy(hits[1].msg:find("player1", 1, true))
        assert.is_truthy(hits[1].msg:find("(7 cards)", 1, true))
    end)

    it("skips an UNNAMED sideboard Deck on player2's sideboard spot", function()
        local main = deck("mainB", "", MAIN_ID, 30, 13, -17)
        local side = deck("sideB", "", SIDE_ID, 7, 17, -17)
        _G.getAllObjects = function()
            return { side, main }
        end

        Setup.populate_decks_from_table()

        assert.are.equal(30, #State.players.player2.deck)
        assert.are.equal("mainB", primary.player2)
        assert.are.equal(0, #State.players.player1.deck)
    end)

    it("an unnamed Deck away from the sideboard spot is still part of the deck", function()
        -- 2 in from the spot: outside the 1.5 in radius
        local main = deck("mainD", "", MAIN_ID, 30, -13)
        local extra = deck("extraD", "", SIDE_ID, 4, -17, 19)
        _G.getAllObjects = function()
            return { main, extra }
        end

        Setup.populate_decks_from_table()

        assert.are.equal(34, #State.players.player1.deck)
        assert.are.equal(0, #lines_with("Side Deck"))
    end)

    it("the other seat's sideboard spot does not hide a Deck: (-17, -17) is not player1's sideboard", function()
        local main = deck("mainD", "", MAIN_ID, 30, -13)
        local other = deck("otherD", "", SIDE_ID, 4, -17, -17)
        _G.getAllObjects = function()
            return { main, other }
        end

        Setup.populate_decks_from_table()

        assert.are.equal(34, #State.players.player1.deck)
    end)
end)
