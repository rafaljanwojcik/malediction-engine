-- S210 (Nar'Tak stage 15, the deck): Nar'Tak Bluebane is a seeker a player can
-- pick. The menu row (lua/setup.lua SEEKER_LIST), the generated button
-- handlers, the panel's visible buttons, the bot's auto-pick, the confirm
-- button's unpack of the mod's own box (GUID c6c7e7), and the starting state the
-- REAL unpack (Setup.unpack_deck_box) leaves: the legacy Guise of the Videre
-- recorded and registered, 20 echo, the Seeker card recorded, the other 30
-- cards all supported. The bag's CardIDs come from the harness fixture that
-- scripts/gen_seeker_decks.py writes from the mod JSON (the box's Deck in its
-- own order).

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local NARTAK_GUID = "c6c7e7"

-- The box's contents by card (docs/dev/new_seeker_decks_scope.md; the mod's bag).
local BAG_COUNTS = {
    ["Intemerate Charm"] = 1,
    ["Anga-Kith Fangs"] = 2,
    ["Hunter's Scenthound"] = 3,
    ["Striga Hunter"] = 2,
    ["Helena, Bane of the Striga"] = 1,
    ["Break the Striga"] = 3,
    ["Speak no Evil"] = 2,
    ["For Hate's Sake"] = 1,
    ["Nar'Tak Bluebane"] = 1,
    ["Guise of the Videre"] = 1,
    ["Anga Pummeler"] = 3,
    ["Anga Ravager"] = 2,
    ["Ka'Raa, Eyes of Avakra"] = 1,
    ["Warana"] = 3,
    ["Ritual of the Bloodfruit"] = 2,
    ["Triumph Over Weakness"] = 1,
    ["Knight of the Takras"] = 3,
}

local said = {}

local function lines_with(needle)
    local n = 0
    for _, l in ipairs(said) do
        if tostring(l):find(needle, 1, true) then
            n = n + 1
        end
    end
    return n
end

describe("S210 Nar'Tak deck: the seeker menu", function()
    before_each(function()
        _tts_mock.snapshot()
        State.init()
        said = {}
        _G.printToAll = function(s)
            said[#said + 1] = tostring(s)
        end
    end)

    after_each(function()
        State.bot_players = {}
        _tts_mock.restore()
    end)

    it("D1. the panel has a Nar'Tak Bluebane row with a Red and a Blue button, in the Primal group", function()
        local xml = Setup.init_ui()
        assert.is_truthy(xml:find('text="  Nar\'Tak Bluebane"', 1, true), "the row's label")
        assert.is_truthy(xml:find('id="seekerRed_nartak" onClick="onSeekerRed_nartak"', 1, true))
        assert.is_truthy(xml:find('id="seekerBlue_nartak" onClick="onSeekerBlue_nartak"', 1, true))
        -- after In'Gor's row and before the next faction heading (one Primal Blood heading only)
        local ingor = xml:find('id="seekerRed_ingor"', 1, true)
        local nartak = xml:find('id="seekerRed_nartak"', 1, true)
        local fallen = xml:find('text="Legion of the Fallen"', 1, true)
        assert.is_true(ingor < nartak and nartak < fallen)
        local _, primal_headings = xml:gsub('text="Primal Blood"', "")
        assert.are.equal(1, primal_headings)
    end)

    it("D2. the panel is tall enough for its rows (11 seekers, five factions)", function()
        local xml = Setup.init_ui()
        local h = tonumber(xml:match('<Panel id="seekerPanel"%s+height="(%d+)"'))
        -- the VerticalLayout's children: title 30, header 24, a heading of 20 per faction, a row of 28 per
        -- seeker, the skip row 28, a spacer 6 and START GAME 36, spacing 3 between them, padding 10 + 10
        local rows, headings = 0, 0
        for _ in xml:gmatch('<Button id="seekerRed_') do
            rows = rows + 1
        end
        for _ in xml:gmatch('fontSize="13" fontStyle="Bold" alignment="MiddleLeft" preferredHeight="20"') do
            headings = headings + 1
        end
        assert.are.equal(12, rows) -- 11 seekers + Skip
        assert.are.equal(5, headings)
        local children = 2 + headings + rows + 2
        local need = 30 + 24 + 20 * headings + 28 * rows + 6 + 36 + 3 * (children - 1) + 20
        assert.is_true(h >= need, "panel height " .. tostring(h) .. " < " .. need)
    end)

    it("D3. the generated handlers select nartak for either seat", function()
        assert.is_function(rawget(_G, "onSeekerRed_nartak"))
        assert.is_function(rawget(_G, "onSeekerBlue_nartak"))
        rawget(_G, "onSeekerRed_nartak")()
        assert.are.equal("nartak", Setup.get_seeker_selection().red)
        rawget(_G, "onSeekerBlue_nartak")()
        assert.are.equal("nartak", Setup.get_seeker_selection().blue)
    end)

    it("D4. the bot's auto-pick draws from all eleven seekers but the other seat's, nartak included", function()
        State.bot_players = { player2 = true }
        Setup.select_seeker("red", "sigrith")
        local real_random = math.random
        local sizes = {}
        math.random = function(a, b) -- luacheck: ignore 122
            if a == 1 and b then
                sizes[#sizes + 1] = b
                return 4 -- the pool order is SEEKER_LIST's less sigrith: auric, thundersteps, ingor, nartak
            end
            return real_random(a, b)
        end
        Setup.select_seeker("blue", "none")
        local ok, picked = pcall(Setup._auto_pick_bot_seekers)
        math.random = real_random -- luacheck: ignore 122
        assert.is_true(ok, tostring(picked))
        assert.are.same({ 10 }, sizes)
        assert.are.equal("nartak", picked.blue)
        assert.are.equal("nartak", Setup.get_seeker_selection().blue)
        assert.are.equal(1, lines_with("plays Nar'Tak Bluebane."))
    end)

    it("D5. confirming a nartak seat unpacks the mod's own box, c6c7e7", function()
        local unpacked = {}
        Setup.unpack_deck_box = function(guid, color)
            unpacked[color] = guid
        end
        Setup.select_seeker("red", "nartak")
        Setup.select_seeker("blue", "ingor")
        onConfirmSeekers()
        assert.are.equal(NARTAK_GUID, unpacked.Red)
        assert.are.equal("7fc030", unpacked.Blue)
    end)
end)

describe("S210 Nar'Tak deck: the box", function()
    before_each(function()
        _tts_mock.snapshot()
    end)

    after_each(function()
        _tts_mock.restore()
    end)

    it("B1. the harness fixture holds the box's 32 cards, by card as the bag ships them", function()
        local box = Game.DECKS.nartak
        assert.is_table(box, "scripts/bot_match/seeker_decks.lua has no nartak deck")
        assert.are.equal(NARTAK_GUID, box.box_guid)
        assert.are.equal("primal", box.faction)
        assert.are.equal(32, #box.card_ids)
        local counts = {}
        for _, cid in ipairs(box.card_ids) do
            assert.is_true(cid >= 18100 and cid <= 19700, tostring(cid))
            local name = CARD_ID_MAP[cid]
            assert.is_string(name, tostring(cid))
            counts[name] = (counts[name] or 0) + 1
        end
        assert.are.same(BAG_COUNTS, counts)
    end)

    it("B2. every card resolves to a supported CARD_DB row: 30 deck cards, the Seeker, the Legacy", function()
        local d = Game.resolve_deck("nartak")
        assert.are.same({}, d.unmapped)
        assert.are.equal("Nar'Tak Bluebane", d.seeker)
        assert.are.equal("Guise of the Videre", d.legacy)
        assert.are.equal(30, #d.deck)
        for _, name in ipairs(d.deck) do
            local cd = CARD_DB[name]
            assert.is_table(cd, name)
            assert.is_nil(cd.unsupported, name)
            assert.is_true(cd.card_type ~= "seeker" and cd.card_type ~= "legacy", name)
        end
        assert.are.equal(20, CARD_DB["Guise of the Videre"].echo_cost)
    end)

    it("B3. the box's 16 models are each unit card's copies plus the Seeker, each with a base size", function()
        local models = Game.models_of("nartak")
        assert.are.equal(16, #models)
        for _, name in ipairs(models) do
            assert.is_truthy(Game.base_radius_of(name), name)
        end
    end)

    it("B4. the harness terrain for nartak is the box's five Astarian Pathways pieces", function()
        local list = Game.terrain_of("nartak")
        assert.is_table(list)
        assert.are.equal(5, #list)
        local scales = {}
        for i, rec in ipairs(list) do
            assert.are.equal("terrain_" .. i, rec.key)
            assert.are.equal("Astarian Pathways", rec.card_name)
            scales[#scales + 1] = string.format("%.3f", rec.scale[1])
        end
        table.sort(scales)
        -- the scales of the five tokens in the mod's Nar'Tak Terrain bag (the same five pieces as Auric's)
        assert.are.same({ "0.999", "1.000", "1.101", "1.703", "2.118" }, scales)
    end)
end)

describe("S210 Nar'Tak deck: the harness's use counters (scripts/bot_match/usage.lua)", function()
    before_each(function()
        _tts_mock.snapshot()
        State.init()
    end)

    after_each(function()
        Game.Usage.res = nil
        _tts_mock.restore()
    end)

    it("G1. counts a spell, a skill and a discard answer by seat while a game runs, nothing between games", function()
        assert.is_true(Game.Usage._installed)
        local res = { player1 = {}, player2 = {} }
        Game.Usage.res = res
        State.units.k1 = { owner = "player2", card_name = "Knight of the Takras" }
        Events.fire("on_spell_played", { player_key = "player1", card_name = "Warana" })
        Events.fire("on_skill_used", { unit_id = "k1", skill_name = "Rushdown" })
        State.set_pending_decision({
            type = "optional_discard",
            player_key = "player2",
            context = { source = "Harvest", candidates = { "Warana" } },
            callback = function() end,
        })
        State.resolve_decision({ card_name = "Warana" })
        assert.are.same({ ["spell:Warana"] = 1 }, res.player1)
        assert.are.equal(1, res.player2["skill:Rushdown"])
        assert.are.equal(1, res.player2["answer:optional_discard:Harvest:discard"])
        Game.Usage.res = nil
        Events.fire("on_spell_played", { player_key = "player1", card_name = "Warana" })
        assert.are.equal(1, res.player1["spell:Warana"])
    end)
end)

describe("S210 Nar'Tak deck: the real unpack", function()
    local saved_get

    before_each(function()
        _tts_mock.snapshot()
        State.init()
        Events.reset()
        EffectRegistry.reset()
        saved_get = _G.getObjectFromGUID
    end)

    after_each(function()
        _G.getObjectFromGUID = saved_get
        _tts_mock.restore()
    end)

    ---A cloned box whose Deck holds the shipped CardIDs (GUIDs c1..c32).
    local function fake_box(card_ids)
        local contained = {}
        for i, cid in ipairs(card_ids) do
            contained[i] = { CardID = cid, GUID = "c" .. i }
        end
        local taken = {}
        local deck_obj = {
            getData = function()
                return { ContainedObjects = contained }
            end,
            takeObject = function(opts)
                taken[#taken + 1] = opts.guid
                local card_obj = {
                    getGUID = function()
                        return "out_" .. tostring(opts.guid)
                    end,
                }
                if opts.callback_function then
                    opts.callback_function(card_obj)
                end
                return card_obj
            end,
            shuffle = function() end,
        }
        local bag = {
            getObjects = function()
                return { { name = "Deck", guid = "deckguid" } }
            end,
            takeObject = function(opts)
                if opts.callback_function then
                    opts.callback_function(deck_obj)
                end
                return deck_obj
            end,
            destruct = function() end,
        }
        return {
            clone = function()
                return bag
            end,
        }, taken
    end

    it("U1. a seat that picks nartak gets Guise of the Videre, 20 echo and Nar'Tak Bluebane", function()
        local box, taken = fake_box(Game.DECKS.nartak.card_ids)
        local asked = nil
        _G.getObjectFromGUID = function(guid)
            asked = guid
            return box
        end
        local done = false
        Setup.unpack_deck_box(NARTAK_GUID, "Blue", function()
            done = true
        end)
        assert.is_true(done)
        assert.are.equal(NARTAK_GUID, asked)
        local p = State.players.player2
        assert.are.equal("Guise of the Videre", p.legacy_card)
        assert.are.equal(20, p.echo)
        assert.are.equal("Nar'Tak Bluebane", p.seeker_card)
        assert.are.same({ "Guise of the Videre" }, State._legacy_effects.player2)
        assert.is_true(Legacies.seat_has_legacy_skill("player2", "Stone's Dominance"))
        assert.is_true(Legacies.seat_has_legacy_skill("player2", "Bloodboil"))
        -- Stone's Dominance's handler is live for this session (no reload needed)
        assert.is_table(Events._handlers_by_source["legacy:stones_dominance:player2"])
        -- exactly the Seeker and the Legacy came out of the deck; the other 30 stay in it
        assert.are.equal(2, #taken)
        assert.are.same({}, State._legacy_effects.player1 or {})
    end)
end)
