-- S252 (owner's request of 2026-12-15, design "A2, duel frame" chosen 2026-12-16): the seeker picking panel
-- shows each seat's picked Seeker card inside the panel, Red's in a wing on the left and Blue's in a wing on
-- the right. The card face is cut out of the deck's own image sheet, read from the Seeker's deck box.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local SHEET = "https://example.invalid/sheet170/"

---A deck box as getData() gives it: a Deck whose cards share one CustomDeck sheet (the shape of the eleven
---boxes with an 8 x 4 sheet; ids as in the mod: sheet 170, the Seeker's own card at 17024).
local function box_data(ids, sheets)
    local cards = {}
    for _, id in ipairs(ids) do
        cards[#cards + 1] = { Name = "Card", Nickname = "", CardID = id }
    end
    return {
        Name = "Bag",
        ContainedObjects = {
            { Name = "Custom_Model", Nickname = "terrain" },
            { Name = "Deck", ContainedObjects = cards, CustomDeck = sheets },
        },
    }
end

local function record_writes(ui)
    local writes = {}
    rawset(ui, "setAttribute", function(id, attr, value)
        writes[id .. "." .. attr] = value
    end)
    return writes
end

describe("S252 the picked Seeker's card in the picking panel", function()
    local ui = UI
    local saved_attr, saved_get
    local boxes

    before_each(function()
        _tts_mock.snapshot()
        State.init()
        Setup._forget_seeker_card_faces()
        saved_attr, saved_get = ui.setAttribute, _G.getObjectFromGUID
        boxes = {}
        _G.getObjectFromGUID = function(guid)
            local data = boxes[guid]
            return data
                    and {
                        getData = function()
                            return data
                        end,
                    }
                or nil
        end
    end)

    after_each(function()
        rawset(ui, "setAttribute", saved_attr)
        _G.getObjectFromGUID = saved_get
        Setup.clear_seeker("red")
        Setup.clear_seeker("blue")
        _tts_mock.restore()
    end)

    local SIGRITH_BOX = "a68ad4"
    local function sigrith_box()
        boxes[SIGRITH_BOX] = box_data(
            { 17000, 17001, 17024, 17031 },
            { ["170"] = { FaceURL = SHEET, NumWidth = 8, NumHeight = 4 } }
        )
    end

    it("A1. the panel has a card slot per seat inside its own width, hidden behind the seat's name", function()
        local xml = Setup.init_ui()
        local w = tonumber(xml:match('<Panel id="seekerPanel"%s+height="%d+" width="(%d+)"'))
        local tile = tonumber(xml:match('<Panel id="seekerRedTile_sigrith" preferredWidth="(%d+)"'))
        -- S351: twelve tiles a row (the custom-deck tile moved into the Decks screen's Custom)
        local rows = 12 * tile + 11 * 6 + 32
        -- two wings of 302 (card 270, frame 4 + 4, margin 12 + 12)
        assert.are.equal(rows + 604, w)
        -- a 16:10 screen is 1728 wide at the interface's height of 1080
        assert.is_true(w <= 1728, "panel width " .. tostring(w))
        for _, cap in ipairs({ "Red", "Blue" }) do
            local slot = xml:match('<Panel id="seeker' .. cap .. 'Card"[^>]*>')
            assert.is_truthy(slot, cap)
            assert.is_truthy(
                slot:find('rectAlignment="' .. (cap == "Red" and "MiddleLeft" or "MiddleRight") .. '"', 1, true)
            )
            assert.is_truthy(slot:find('offsetXY="' .. (cap == "Red" and "12 0" or "-12 0") .. '"', 1, true))
            assert.is_truthy(slot:find('width="278"', 1, true))
            local mask = xml:match('<Mask id="seeker' .. cap .. 'CardMask"[^>]*>')
            assert.is_truthy(mask:find('active="false"', 1, true))
            assert.is_truthy(mask:find('width="270"', 1, true))
            assert.is_truthy(mask:find('height="378"', 1, true))
            assert.is_truthy(xml:find('<Text id="seeker' .. cap .. 'CardHint"', 1, true))
        end
    end)

    it("A2. every part placed by hand is out of the panel's layout, and the panel has no outline", function()
        local xml = Setup.init_ui()
        local n = 0
        for line in xml:gmatch("[^\n]+") do
            if line:match("^  <Panel ") then
                n = n + 1
                assert.is_truthy(line:find('ignoreLayout="true"', 1, true), line)
            end
        end
        -- the plate, 2 title rules, the VS mark, 2 pop-outs, 2 card slots, 2 enlarged cards (no frame edges:
        -- the panel has no outer outline; no fade strips: the background image carries the seat colours)
        assert.are.equal(10, n)
        -- the background: one image over the whole panel, out of the layout, taking no clicks, drawn first
        local w, h = xml:match('<Panel id="seekerPanel"%s+height="(%d+)" width="(%d+)"')
        local art = xml:match('<Image ignoreLayout="true" raycastTarget="false" image="engineSeekerPanelArt"[^>]*>')
        assert.is_truthy(art, "no background image")
        assert.is_truthy(art:find('width="' .. h .. '" height="' .. w .. '"', 1, true))
        assert.is_true(xml:find(art, 1, true) < xml:find("<VerticalLayout", 1, true))
        local head = xml:match('<Panel id="seekerPanel".->')
        assert.is_nil(head:find("outline", 1, true))
        -- solid, so nothing on the table shows through it
        assert.is_truthy(head:find('color="#141012FF"', 1, true))
        -- the main menu's colours: no gold frame anywhere, and the VS mark is plain text with no box
        assert.is_nil(xml:find('color="#FFD700" />', 1, true))
        assert.is_nil(xml:find('outline="#FFD700"', 1, true))
        -- no frame round a card: the slot and the enlarged card are see-through panels
        for _, id in ipairs({ "seekerRedCard", "seekerBlueCard", "seekerRedCardBig", "seekerBlueCardBig" }) do
            assert.is_truthy(xml:match('<Panel id="' .. id .. '"[^>]*color="#00000000"'), id)
        end
        assert.is_truthy(xml:find('text="VS" color="#A09890"', 1, true))
    end)

    it("B1. a pick shows the Seeker's own card: its sheet, drawn whole, moved so its cell is in the window", function()
        sigrith_box()
        local writes = record_writes(ui)
        Setup.select_seeker("red", "sigrith")
        assert.are.equal(SHEET, writes["seekerRedCardImg.image"])
        assert.are.equal("2160", writes["seekerRedCardImg.width"]) -- 8 x 270
        assert.are.equal("1512", writes["seekerRedCardImg.height"]) -- 4 x 378
        -- cell 24 of 8 columns: column 0, row 3 -> up by three cards
        assert.are.equal("0 1134", writes["seekerRedCardImg.offsetXY"])
        assert.are.equal("true", writes["seekerRedCardMask.active"])
        assert.are.equal("false", writes["seekerRedCardHint.active"])
        assert.is_nil(writes["seekerBlueCardMask.active"])
    end)

    it("B2. the cell's column moves the sheet left (a made-up cell: every real 8 x 4 box has cell 24)", function()
        local saved = CARD_ID_MAP[17013]
        CARD_ID_MAP[17013] = CARD_ID_MAP[17024]
        boxes[SIGRITH_BOX] = box_data({ 17000, 17013 }, { ["170"] = { FaceURL = SHEET, NumWidth = 8, NumHeight = 4 } })
        local writes = record_writes(ui)
        Setup.select_seeker("blue", "sigrith")
        CARD_ID_MAP[17013] = saved
        -- cell 13: column 5, row 1
        assert.are.equal("-1350 378", writes["seekerBlueCardImg.offsetXY"])
    end)

    it("B3. a card with a sheet of its own (1 x 1, on the card) is shown whole", function()
        local id = nil
        for cid, name in pairs(CARD_ID_MAP) do
            local db = CARD_DB[name]
            if db and db.card_type == "seeker" and cid % 100 == 0 and name:find("Nar'Tak", 1, true) then
                id = (id and id < cid) and id or cid
            end
        end
        assert.is_truthy(id, "no Nar'Tak seeker id in CARD_ID_MAP")
        local data = box_data({ id }, {})
        data.ContainedObjects[2].ContainedObjects[1].CustomDeck = {
            [tostring(math.floor(id / 100))] = {
                FaceURL = "https://example.invalid/nartak/",
                NumWidth = 1,
                NumHeight = 1,
            },
        }
        boxes["c6c7e7"] = data
        local writes = record_writes(ui)
        Setup.select_seeker("blue", "nartak")
        assert.are.equal("https://example.invalid/nartak/", writes["seekerBlueCardImg.image"])
        assert.are.equal("270", writes["seekerBlueCardImg.width"])
        assert.are.equal("378", writes["seekerBlueCardImg.height"])
        assert.are.equal("0 0", writes["seekerBlueCardImg.offsetXY"])
    end)

    it("C1. taking the pick back, or picking the custom deck, shows the seat's name in the slot again", function()
        sigrith_box()
        Setup.select_seeker("red", "sigrith")
        local writes = record_writes(ui)
        Setup.clear_seeker("red")
        assert.are.equal("false", writes["seekerRedCardMask.active"])
        assert.are.equal("true", writes["seekerRedCardHint.active"])
        assert.are.equal("RED\n<size=15>pick a Seeker</size>", writes["seekerRedCardHint.text"])
        Setup.select_seeker("blue", "none")
        assert.are.equal("false", writes["seekerBlueCardMask.active"])
        assert.are.equal("BLUE\n<size=15>custom deck</size>", writes["seekerBlueCardHint.text"])
    end)

    it("C2. a box that is not there, or holds no Seeker card, leaves the name; a later pick looks again", function()
        local writes = record_writes(ui)
        Setup.select_seeker("red", "sigrith")
        assert.are.equal("false", writes["seekerRedCardMask.active"])
        assert.are.equal("true", writes["seekerRedCardHint.active"])
        -- no card of type "seeker" in the deck
        boxes[SIGRITH_BOX] = box_data({ 17000, 17001 }, { ["170"] = { FaceURL = SHEET, NumWidth = 8, NumHeight = 4 } })
        assert.is_nil(Setup.seeker_card_face("sigrith"))
        -- a sheet with no grid is not shown
        boxes[SIGRITH_BOX] = box_data({ 17024 }, { ["170"] = { FaceURL = SHEET } })
        assert.is_nil(Setup.seeker_card_face("sigrith"))
        sigrith_box()
        Setup.select_seeker("red", "sigrith")
        assert.are.equal("true", writes["seekerRedCardMask.active"])
        assert.are.equal(SHEET, writes["seekerRedCardImg.image"])
    end)

    it("C3. getData throwing does not stop the pick", function()
        _G.getObjectFromGUID = function()
            return {
                getData = function()
                    error("gone")
                end,
            }
        end
        local writes = record_writes(ui)
        assert.has_no.errors(function()
            Setup.select_seeker("red", "sigrith")
        end)
        assert.are.equal("Sigrith Andravos", writes["seekerRedName.text"])
        assert.are.equal("true", writes["seekerRedCardHint.active"])
    end)

    it("A3. the plate behind the rows covers both seats: two name lines, two rows of tiles, three gaps", function()
        local xml = Setup.init_ui()
        local tile = tonumber(xml:match('<Panel id="seekerRedTile_sigrith" preferredWidth="(%d+)"'))
        local top, h =
            xml:match('rectAlignment="UpperCenter" offsetXY="0 %-(%d+)" width="%d+" height="(%d+)"%s+color="#1C171980"')
        assert.is_truthy(top, "no plate")
        -- the first name line starts at 16 + 34 + 6 = 56; the plate has 4 above and 4 below
        assert.are.equal(52, tonumber(top))
        assert.are.equal(2 * (40 + tile) + 18 + 8, tonumber(h))
        assert.is_nil(xml:match('color="#1C171980" outline'))
    end)

    it("E1. the pointer on a slot with a card shows that card enlarged over the slot; leaving hides it", function()
        sigrith_box()
        Setup.select_seeker("red", "sigrith")
        local writes = record_writes(ui)
        onSeekerCardHover(nil, nil, "seekerRedCard")
        assert.are.equal(SHEET, writes["seekerRedCardBigImg.image"])
        assert.are.equal("3440", writes["seekerRedCardBigImg.width"]) -- 8 x 430
        assert.are.equal("2408", writes["seekerRedCardBigImg.height"]) -- 4 x 602
        assert.are.equal("0 1806", writes["seekerRedCardBigImg.offsetXY"])
        assert.are.equal("true", writes["seekerRedCardBig.active"])
        onSeekerCardHoverEnd(nil, nil, "seekerRedCard")
        assert.are.equal("false", writes["seekerRedCardBig.active"])
        local xml = Setup.init_ui()
        local big = xml:match('<Panel id="seekerRedCardBig"[^>]*>')
        assert.is_truthy(big:find('active="false"', 1, true))
        assert.is_truthy(big:find('raycastTarget="false"', 1, true))
        assert.is_truthy(big:find('offsetXY="12 0"', 1, true))
        assert.is_truthy(xml:match('<Panel id="seekerBlueCardBig"[^>]*>'):find('offsetXY="-12 0"', 1, true))
    end)

    it("E2. a slot with no card shows nothing enlarged; a pick taken back hides the enlarged card", function()
        local writes = record_writes(ui)
        onSeekerCardHover(nil, nil, "seekerBlueCard")
        assert.are.equal("false", writes["seekerBlueCardBig.active"])
        assert.is_nil(writes["seekerBlueCardBigImg.image"])
        sigrith_box()
        Setup.select_seeker("blue", "sigrith")
        onSeekerCardHover(nil, nil, "seekerBlueCard")
        assert.are.equal("true", writes["seekerBlueCardBig.active"])
        Setup.clear_seeker("blue")
        assert.are.equal("false", writes["seekerBlueCardBig.active"])
        onSeekerCardHover(nil, nil, "seekerBlueCard")
        assert.are.equal("false", writes["seekerBlueCardBig.active"])
        -- an id that is not a card slot changes nothing
        local before = writes["seekerRedCardBig.active"]
        onSeekerCardHover(nil, nil, "seekerRed_sigrith")
        assert.are.equal(before, writes["seekerRedCardBig.active"])
    end)

    it("D1. the pop-out over a portrait is placed after the left wing", function()
        local writes = record_writes(ui)
        onSeekerHover(nil, nil, "seekerRed_sigrith")
        -- first tile: kept 4 inside the rows, which start at 302
        assert.are.equal("306 -62", writes["seekerRedPop.offsetXY"])
    end)
end)
