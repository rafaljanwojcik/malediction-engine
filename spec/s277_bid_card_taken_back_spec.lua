-- S277: a bid card the player takes back into the hand by themselves.
--
-- Player report (2026-12-22): some cards in the hand showed their backs to
-- their owner. The bid zone's enter event fires while a card is still HELD,
-- so a card dragged over the bid area during a bid prompt is stored as the
-- bid, the confirm prompt comes up and `Bridge.conceal_bid_card` arms a flip
-- for the moment the player lets go. Let go over the hand, the card was still
-- the stored bid card (only the Return button cleared the slot), so the armed
-- flip turned it face-down IN THE HAND, where it stays unreadable.
--
-- WHAT IS UNDER TEST.
--   * a stored bid card let go in a hand takes the bid back: the confirm
--     prompt is cancelled, the slot is cleared, the card is face up, and the
--     armed flip does nothing;
--   * the armed flip never turns a card in a hand face-down, whoever wins the
--     race with the drop event;
--   * a stored bid card that is NOT the one under the confirm prompt (the
--     challenger's confirmed card during the holder's bid) is left alone;
--   * a card let go in the bid zone is still concealed.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("movement")
require("geometry")
require("engagement")
require("hud_compat")
require("combat")
require("phases")
require("bidding")
require("bridge")
require("terrain")
require("placement")
require("ui")
_G.Setup = _G.Setup or {}
_G.Setup.init_ui = _G.Setup.init_ui or function()
    return ""
end
require("main")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S277 a bid card taken back into the hand", function()
    local hands
    local zone_objects
    local saved_get
    local shown

    local function card(guid, name, owner)
        local c = _tts_mock.make_object({ guid = guid, type = "Card" })
        local rot = { x = 0, y = 180, z = 0 }
        c.getName = function()
            return name
        end
        c.getRotation = function()
            return { x = rot.x, y = rot.y, z = rot.z }
        end
        c.setRotation = function(r)
            rot = { x = r.x or r[1] or 0, y = r.y or r[2] or 0, z = r.z or r[3] or 0 }
        end
        c.face_down = function()
            return rot.z == 180
        end
        Bridge._card_owners[guid] = owner
        return c
    end

    ---The player drags `c` over the bid area: the zone event fires while held.
    local function drag_over_bid_zone(c, color)
        c.held_by_color = color
        local zone = _tts_mock.make_object({ guid = "bidzone" })
        zone.getGUID = function()
            return "bidzone"
        end
        onObjectEnterZone(zone, c)
        -- TTS's drop-snap undoes a rotation written to a held card.
        c.setRotation({ x = 0, y = 180, z = 0 })
    end

    ---The player lets go of `c` over the hand strip of `color`.
    local function let_go_in_hand(c, color)
        c.held_by_color = nil
        table.insert(hands[color], c)
        onObjectDrop(color, c)
        _tts_mock.wait_settle()
    end

    before_each(function()
        State.init()
        Events.reset()
        Placement.reset()
        State.placement.stage = "done"
        State.players.player1.color = "Red"
        State.players.player2.color = "Blue"
        State.players.player1.hand = { "Unmake", "Retribution" }
        State.players.player2.hand = { "Retribution" }
        State.current_phase = "setup"
        State.pending_decision = { type = "setup_bid", player_key = "player1" }
        hands = { Red = {}, Blue = {} }
        local players = {}
        for _, col in ipairs({ "Red", "Blue" }) do
            players[col] = {
                color = col,
                seated = true,
                getHandObjects = function()
                    return hands[col]
                end,
            }
        end
        _G.Player = players
        _G.getSeatedPlayers = function()
            return { "Red", "Blue" }
        end
        _G.printToAll = function() end
        _G.printToColor = function() end
        zone_objects = {}
        Bridge._bid_zone_guids = { player1 = "bidzone", player2 = "bidzone" }
        Bridge._bid_card_objects = {}
        saved_get = _G.getObjectFromGUID
        _G.getObjectFromGUID = function(g)
            if g == "bidzone" then
                local z = _tts_mock.make_object({ guid = "bidzone" })
                z.getObjects = function()
                    return zone_objects
                end
                return z
            end
            return saved_get(g)
        end
        shown = 0
        local real_show = UI_Decision.show
        stub(UI_Decision, "show", function(d)
            shown = shown + 1
            return real_show(d)
        end)
        if UI_Decision.is_bid_confirm_active() then
            UI_Decision.resolve_bid_confirm("cancel")
        end
        shown = 0
    end)

    after_each(function()
        if UI_Decision.is_bid_confirm_active() then
            UI_Decision.resolve_bid_confirm("cancel")
        end
        _G.getObjectFromGUID = saved_get
        Bridge._bid_card_objects = {}
    end)

    for _, hot_seat in ipairs({ true, false }) do
        local mode = hot_seat and "hot seat" or "online"

        it(mode .. ": let go in the hand, it takes the bid back and stays face up", function()
            State.set_hot_seat(hot_seat)
            local c = card("b1", "Unmake", "player1")
            drag_over_bid_zone(c, "Red")
            assert.is_true(UI_Decision.is_bid_confirm_active(), "PRECONDITION: the confirm came up on the drag")
            assert.is_true(Bridge._is_stored_bid_card(c), "PRECONDITION: the card is the stored bid")

            let_go_in_hand(c, "Red")

            assert.is_false(c.face_down(), "the card is face-down in its owner's hand")
            assert.is_false(Bridge._is_stored_bid_card(c), "the bid slot still holds a card that is in the hand")
            assert.is_false(
                UI_Decision.is_bid_confirm_active(),
                "the confirm prompt is still up for a card in the hand"
            )
            assert.are.equal(1, shown, "the bid prompt was not shown again")
            State.set_hot_seat(true)
        end)
    end

    it("the armed flip does not touch a card in a hand, even if it runs before the drop event", function()
        local c = card("b1", "Unmake", "player1")
        drag_over_bid_zone(c, "Red")
        c.held_by_color = nil
        table.insert(hands.Red, c)
        -- the Wait poll sees the release first; onObjectDrop has not run
        _tts_mock.wait_settle()
        assert.is_false(c.face_down(), "the armed flip turned a card in the hand face-down")
    end)

    it("a card let go in the bid zone is still turned face-down", function()
        local c = card("b1", "Unmake", "player1")
        drag_over_bid_zone(c, "Red")
        c.held_by_color = nil
        zone_objects = { c }
        onObjectDrop("Red", c)
        _tts_mock.wait_settle()
        assert.is_true(c.face_down(), "the bid card lies face up on the table")
        assert.is_true(UI_Decision.is_bid_confirm_active())
        assert.is_true(Bridge._is_stored_bid_card(c))
    end)

    it("another seat's stored bid card landing in a hand does not cancel this confirm", function()
        -- the challenger's confirmed card lies stored while the holder bids
        local theirs = card("b9", "Retribution", "player2")
        Bridge._bid_card_objects.player2 = theirs
        local mine = card("b1", "Unmake", "player1")
        drag_over_bid_zone(mine, "Red")
        zone_objects = { mine }
        mine.held_by_color = nil
        onObjectDrop("Red", mine)

        let_go_in_hand(theirs, "Blue")

        assert.is_true(UI_Decision.is_bid_confirm_active(), "the holder's confirm was cancelled by another card")
        assert.is_true(Bridge._is_stored_bid_card(mine))
        assert.is_true(Bridge._is_stored_bid_card(theirs), "a confirmed bid was dropped from its slot")
    end)
end)
