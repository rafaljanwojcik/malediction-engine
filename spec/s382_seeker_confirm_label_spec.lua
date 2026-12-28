-- S382 (owner's review of the Decks screen recordings, item 3): the SELECT YOUR SEEKERS panel's confirm button
-- leads to the Decks screen in the engine flow, so it says "NEXT: DECKS" there; wherever confirming starts the game
-- at once (the engine switched off, a lesson, the tutorial, a seat on the Deck Importer) it keeps "START GAME"
-- (lua/setup.lua Setup.seeker_confirm_label / Setup.paint_seeker_confirm).
require("spec.tts_mock")
require("lua.config")
require("lua.cards")
require("lua.card_id_map_overrides")
require("lua.state")
require("lua.events")
require("lua.phases")
require("lua.ui")
require("lua.setup")
require("lua.effects.registry")
require("lua.bridge")
require("lua.data.card_spawn_db")
require("lua.data.deck_lists")
require("lua.deck_build")
require("lua.loading")
require("lua.decks_ui")

local writes

local function record()
    writes = {}
    rawset(UI, "setAttribute", function(id, attr, value)
        writes[id .. "." .. attr] = value
    end)
end

local function attr(tag, name)
    return tag and tag:match("%s" .. name .. '="([^"]*)"')
end

before_each(function()
    _tts_mock.snapshot()
    State.init()
    State.bot_players = {}
    State.remote_players = {}
    rawset(_G, "EngineMode", { enabled = true })
    rawset(_G, "Lesson", nil)
    rawset(_G, "Tutorial", nil)
    Setup.clear_seeker("red")
    Setup.clear_seeker("blue")
    record()
end)

after_each(function()
    Setup.clear_seeker("red")
    Setup.clear_seeker("blue")
    _tts_mock.restore()
end)

describe("S382 L: the Seeker panel's confirm button", function()
    it("L1. the engine flow with the Decks screen: NEXT: DECKS, painted and declared", function()
        assert.are.equal("NEXT: DECKS", Setup.seeker_confirm_label())
        Setup.paint_seeker_confirm()
        assert.are.equal("NEXT: DECKS", writes["seekerConfirm.text"])
        local tag = Setup.init_ui():match('<Button id="seekerConfirm"[^>]*>')
        assert.are.equal("NEXT: DECKS", attr(tag, "text"))
        assert.are.equal("onConfirmSeekers", attr(tag, "onClick"))
    end)

    it("L2. the engine switched off (the author's hand-played Clash): START GAME", function()
        EngineMode.enabled = false
        assert.are.equal("START GAME", Setup.seeker_confirm_label())
        Setup.paint_seeker_confirm()
        assert.are.equal("START GAME", writes["seekerConfirm.text"])
        assert.are.equal("START GAME", attr(Setup.init_ui():match('<Button id="seekerConfirm"[^>]*>'), "text"))
    end)

    it("L3. a lesson or the tutorial (no Decks screen): START GAME", function()
        rawset(_G, "Lesson", { on = true })
        assert.are.equal("START GAME", Setup.seeker_confirm_label())
        rawset(_G, "Lesson", nil)
        rawset(_G, "Tutorial", { on = true })
        assert.are.equal("START GAME", Setup.seeker_confirm_label())
    end)

    it(
        "L4. a pick repaints it: a seat on the Deck Importer (none) starts at once, a Seeker again goes to Decks",
        function()
            Setup.select_seeker("red", "none")
            assert.are.equal("START GAME", writes["seekerConfirm.text"])
            Setup.select_seeker("red", "sigrith")
            assert.are.equal("NEXT: DECKS", writes["seekerConfirm.text"])
            Setup.select_seeker("blue", "none")
            assert.are.equal("START GAME", writes["seekerConfirm.text"])
            Setup.clear_seeker("blue")
            assert.are.equal("NEXT: DECKS", writes["seekerConfirm.text"])
        end
    )
end)
