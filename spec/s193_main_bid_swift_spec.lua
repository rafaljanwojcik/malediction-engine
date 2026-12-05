-- S193 stage S2B (online fix list 6.1, 6.10 + B17, and the S1D onLoad
-- wiring for 6.4).
--
-- WHAT IS UNDER TEST.
--   * 6.1: online, while a bid decision is pending, a card from the BIDDER's
--     hand let go outside the bid zone goes back to the hand with a private
--     line "Drop your bid card inside the gold square". A drop inside the
--     zone, hot seat and a nil colour are unchanged.
--   * 6.10: a card dropped on a swift_reaction prompt is an answer, as the
--     quiet-point window's drop is (`_handle_proactive_window_card_drop`):
--     the card's owner must be the responder and the card one the window
--     offered; then the drop resolves { card_name }. The physical card goes
--     back to the hand first (B17): the reaction's own discard
--     (Bridge._on_card_discarded_reactive_swift) takes the card out of the
--     HAND by name, and the single spell-drop capture slot may hold the
--     INTERRUPTED seat's dragged card, so the drop must not overwrite it.
--     Any other card is still refused and sent home.
--   * 6.4: onLoad labels every live standee a few frames after the hot-seat
--     refresh (Bridge.label_all_standees).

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

describe("S193 S2B 6.1 / 6.10 / 6.4", function()
    local returned -- { pk, guid } Bridge.move_card_to_hand calls
    local resolved
    local said, told
    local zone_objects
    local saved_get

    local function seat(colors)
        local set = {}
        for _, c in ipairs(colors) do
            set[c] = true
        end
        local players = {}
        for _, c in ipairs({ "Red", "Blue" }) do
            players[c] = {
                color = c,
                seated = set[c] == true,
                getHandObjects = function()
                    return {}
                end,
            }
        end
        _G.Player = players
        _G.getSeatedPlayers = function()
            return colors
        end
    end

    local function card(guid, name, owner)
        local c = _tts_mock.make_object({ guid = guid, type = "Card" })
        c.getName = function()
            return name
        end
        if owner then
            Bridge._card_owners[guid] = owner
        end
        return c
    end

    local function told_to(color, needle)
        for _, t in ipairs(told) do
            if t.color == color and t.msg:find(needle, 1, true) then
                return true
            end
        end
        return false
    end

    local function said_any(needle)
        for _, m in ipairs(said) do
            if type(m) == "string" and m:find(needle, 1, true) then
                return true
            end
        end
        return false
    end

    before_each(function()
        State.init()
        Events.reset()
        Placement.reset()
        State.placement.stage = "done"
        State.players.player1.color = "Red"
        State.players.player2.color = "Blue"
        State.players.player1.hand = { "Unmake", "Unmake" }
        State.players.player2.hand = { "Retribution" }
        returned, resolved, said, told = {}, {}, {}, {}
        _G.printToAll = function(m)
            table.insert(said, m)
        end
        _G.printToColor = function(m, c)
            table.insert(told, { color = c, msg = tostring(m) })
        end
        UI_Decision.resolve = function(p)
            table.insert(resolved, p)
        end
        Bridge.move_card_to_hand = function(pk, guid)
            table.insert(returned, { pk = pk, guid = guid })
            return true
        end
        zone_objects = {}
        Bridge._bid_zone_guids = { player1 = "bidzone", player2 = "bidzone" }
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
        seat({ "Red", "Blue" })
        State.set_hot_seat(false)
    end)

    after_each(function()
        _G.getObjectFromGUID = saved_get
        State.set_hot_seat(true)
    end)

    -- ------------------------------------------------------------------
    -- 6.1
    -- ------------------------------------------------------------------
    describe("6.1 an off-zone bid drop", function()
        before_each(function()
            State.current_phase = "setup"
            State.pending_decision = { type = "setup_bid", player_key = "player1" }
        end)

        it("goes back to the bidder's hand with a private line", function()
            onObjectDrop("Red", card("b1", "Unmake", "player1"))
            assert.are.same({ { pk = "player1", guid = "b1" } }, returned)
            assert.is_true(told_to("Red", "Drop your bid card inside the gold square"))
            assert.is_false(said_any("gold square"))
        end)

        it("works for the initiative bids too", function()
            State.current_phase = "end_phase"
            State.pending_decision = { type = "initiative_bid_challenger", player_key = "player2" }
            onObjectDrop("Blue", card("b2", "Retribution", "player2"))
            assert.are.same({ { pk = "player2", guid = "b2" } }, returned)
            assert.is_true(told_to("Blue", "gold square"))
        end)

        it("a drop INSIDE the zone is left to the zone door", function()
            local c = card("b1", "Unmake", "player1")
            zone_objects = { c }
            onObjectDrop("Red", c)
            assert.are.same({}, returned)
        end)

        it("the non-bidder's card is not this door's business", function()
            onObjectDrop("Blue", card("b2", "Retribution", "player2"))
            assert.are.same({}, returned)
        end)

        it("hot seat: unchanged", function()
            State.set_hot_seat(true)
            onObjectDrop("Red", card("b1", "Unmake", "player1"))
            assert.are.same({}, returned)
        end)

        it("2.4: the zone's 'not your card' line goes to the seat holding the card", function()
            local c = card("b2", "Retribution", "player2")
            c.held_by_color = "Blue"
            local zone = _tts_mock.make_object({ guid = "bidzone" })
            zone.getGUID = function()
                return "bidzone"
            end
            onObjectEnterZone(zone, c)
            assert.is_true(told_to("Blue", "That's not your card"))
            assert.is_false(said_any("That's not your card"))
        end)

        it("2.4: with no holder, the line goes to the card's owner", function()
            local c = card("b2", "Retribution", "player2")
            local zone = _tts_mock.make_object({ guid = "bidzone" })
            zone.getGUID = function()
                return "bidzone"
            end
            onObjectEnterZone(zone, c)
            assert.is_true(told_to("Blue", "That's not your card"))
        end)

        it("a nil colour: unchanged", function()
            onObjectDrop(nil, card("b1", "Unmake", "player1"))
            assert.are.same({}, returned)
        end)
    end)

    -- ------------------------------------------------------------------
    -- 6.10 + B17
    -- ------------------------------------------------------------------
    describe("6.10 a card dropped on a swift_reaction prompt", function()
        local function window(offered)
            State.current_phase = "action"
            State.pending_decision = {
                type = "swift_reaction",
                player_key = "player2",
                context = { window_type = "on_attack_declared", available_swifts = offered or { "Retribution" } },
            }
        end

        it("the responder's offered card answers the window and goes back to the hand first", function()
            window()
            onObjectDrop("Blue", card("r1", "Retribution", "player2"))
            assert.are.same({ { pk = "player2", guid = "r1" } }, returned)
            assert.are.same({ { card_name = "Retribution" } }, resolved)
        end)

        it("never overwrites the interrupted seat's armed spell-drop capture", function()
            window()
            local armed = { guid = "red_channel", player_key = "player1", card_name = "Unmake" }
            Bridge._pending_spell_drop = armed
            onObjectDrop("Blue", card("r1", "Retribution", "player2"))
            assert.are.equal(armed, Bridge._pending_spell_drop)
            assert.are.equal(1, #resolved)
        end)

        it("a card the window did not offer is refused and sent home", function()
            window({ "Retribution" })
            State.players.player2.hand = { "Retribution", "Unmake" }
            onObjectDrop("Blue", card("u2", "Unmake", "player2"))
            assert.are.equal(0, #resolved)
            assert.are.same({ { pk = "player2", guid = "u2" } }, returned)
        end)

        it("the OTHER seat's card is refused and sent to its owner", function()
            window({ "Unmake" })
            onObjectDrop("Red", card("u1", "Unmake", "player1"))
            assert.are.equal(0, #resolved)
            assert.are.same({ { pk = "player1", guid = "u1" } }, returned)
        end)

        it("hot seat: the drop answers too (a card is authenticated by its hand)", function()
            State.set_hot_seat(true)
            window()
            onObjectDrop("Red", card("r1", "Retribution", "player2"))
            assert.are.same({ { card_name = "Retribution" } }, resolved)
        end)
    end)

    -- ------------------------------------------------------------------
    -- 6.4 onLoad wiring
    -- ------------------------------------------------------------------
    describe("6.4 onLoad labels the standees", function()
        it("schedules Bridge.label_all_standees on a later frame", function()
            local frames = {}
            _G.Wait.frames = function(fn, n)
                table.insert(frames, { fn = fn, n = n })
            end
            local labelled = 0
            Bridge.label_all_standees = function()
                labelled = labelled + 1
                return 0
            end
            _G.JSON.decode = function()
                return nil
            end

            onLoad("")

            assert.are.equal(0, labelled, "not in the same frame: the model scripts rewrite their description")
            local found = nil
            for _, f in ipairs(frames) do
                f.fn()
                if labelled > 0 and not found then
                    found = f
                end
            end
            assert.is_not_nil(found, "a Wait.frames callback labels the standees")
            assert.is_true((found.n or 1) >= 2)
        end)
    end)
end)
