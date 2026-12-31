-- S422 (owner, 2026-12-31: "merge the two"): pairing asked for the Deck Workshop raises BOTH of Tabletop Simulator's
-- permission requests together (the connector's and the deck builder's), so the player answers them in one visit to
-- the Permissions panel instead of two interruptions. The game still wants one click per address, and the card says
-- so. The menu's Hard start asks only for the connector, as before.
require("spec.tts_mock")
require("lua.config")
require("lua.cards")
require("lua.card_id_map_overrides")
require("lua.state")
require("lua.events")
require("lua.phases")
require("lua.ui")
require("lua.setup")
require("lua.data.card_spawn_db")
require("lua.data.deck_lists")
require("lua.deck_build")
require("lua.decks_ui")
require("lua.agent_view")
require("lua.agent_link")

local AL = AgentLink
local attrs, gets, saved_ui, saved_web

before_each(function()
    _tts_mock.snapshot()
    State.init()
    attrs, gets = {}, {}
    saved_web = rawget(_G, "WebRequest")
    _G.WebRequest = {
        custom = function()
            return {}
        end,
        get = function(url, cb)
            table.insert(gets, { url = url, cb = cb })
            return {}
        end,
    }
    saved_ui = _G.UI.setAttribute
    _G.UI.setAttribute = function(id, a, value)
        attrs[id .. "." .. a] = value
    end
    DeckBuild.forget_hosts()
    AL.reset()
end)

after_each(function()
    AL.reset()
    DeckBuild.forget_hosts()
    _G.UI.setAttribute = saved_ui
    _G.WebRequest = saved_web
    _tts_mock.restore()
end)

describe("S422: one visit to the Permissions panel for the Deck Workshop's pairing", function()
    it("1. the Workshop's pairing sends the deck builder's check too; the Hard start does not", function()
        AL.open_panel("start", "Red")
        assert.are.equal(0, #gets)
        AL.reset()
        AL.open_panel("analysis", "Red")
        assert.are.equal(1, #gets)
        assert.are.equal(DeckBuild.PROBE_URL, gets[1].url)
        assert.is_true(DeckBuild.host_pending(DeckBuild.PROBE_HOST))
        -- once only: a second opening while it waits sends nothing more
        AL.open_panel("analysis", "Red")
        assert.are.equal(1, #gets)
    end)

    it("2. the card names both addresses while the deck builder's request waits too", function()
        AL.open_panel("analysis", "Red")
        assert.is_true(AL._show_pair_wait(1))
        assert.are.equal(AL.WAIT_LINE_BOTH, attrs["enginePairWaitLine.text"])
        assert.are.equal(AL.WAIT_NOTE_BOTH, attrs["enginePairWaitNote.text"])
        assert.is_truthy(AL.WAIT_LINE_BOTH:find("both", 1, true))
        assert.is_truthy(AL.WAIT_NOTE_BOTH:find("127.0.0.1", 1, true))
        assert.is_truthy(AL.WAIT_NOTE_BOTH:find("malediction.gg", 1, true))
        assert.is_nil(AL.WAIT_LINE_BOTH:find("[^ -~]"))
        assert.is_nil(AL.WAIT_NOTE_BOTH:find("[^ -~]"))
    end)

    it("3. the deck builder already answered, or a Hard start: the card as it was", function()
        AL.open_panel("analysis", "Red")
        gets[1].cb({})
        assert.is_true(AL._show_pair_wait(1))
        assert.are.equal(AL.WAIT_NOTE, attrs["enginePairWaitNote.text"])
        assert.are_not.equal(AL.WAIT_LINE_BOTH, attrs["enginePairWaitLine.text"])
        AL.reset()
        DeckBuild.forget_hosts()
        attrs = {}
        AL.open_panel("start", "Red")
        assert.is_true(AL._show_pair_wait(2))
        assert.are.equal(AL.WAIT_NOTE, attrs["enginePairWaitNote.text"])
        assert.are_not.equal(AL.WAIT_LINE_BOTH, attrs["enginePairWaitLine.text"])
    end)

    it("4. online (S424): the host's line names both addresses too; one request keeps the plain host line", function()
        local hot_before = State.hot_seat
        State.hot_seat = false
        AL.open_panel("analysis", "Red")
        assert.is_true(AL._show_pair_wait(1))
        assert.are.equal(AL.WAIT_LINE_ONLINE_BOTH, attrs["enginePairWaitLine.text"])
        assert.are.equal(AL.WAIT_NOTE_BOTH, attrs["enginePairWaitNote.text"])
        assert.is_truthy(AL.WAIT_LINE_ONLINE_BOTH:find("The host:", 1, true))
        assert.is_truthy(AL.WAIT_LINE_ONLINE_BOTH:find("both addresses", 1, true))
        assert.is_nil(AL.WAIT_LINE_ONLINE_BOTH:find("[^ -~]"))
        -- the deck builder answered: one request left, the plain host line
        gets[1].cb({})
        assert.is_true(AL._show_pair_wait(1))
        assert.are.equal(AL.WAIT_LINE_ONLINE, attrs["enginePairWaitLine.text"])
        State.hot_seat = hot_before
    end)
end)
