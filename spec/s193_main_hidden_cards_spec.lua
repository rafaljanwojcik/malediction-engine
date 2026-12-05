-- S193 stage S2B (online fix list 2.1): a card out of its owner's hand is
-- hidden from the opponent online, and shown again where main.lua puts it
-- back or makes it public.
--
-- WHAT IS UNDER TEST (main.lua's half; the other reveal points -- deploy
-- confirm, the bid reveal, a card the HUD returns to hand -- live in ui.lua /
-- bridge.lua and are reported to their owners):
--   * onObjectPickUp: online, a card the PICKER owns (the engine's ownership
--     tag says so and its name is in that seat's logical hand) gets
--     Bridge.hide_card_from_opponent -> setHiddenFrom({ opponent colour }).
--     Not for the other seat's card, not for a seeker (public), not in hot
--     seat, not for a nil colour.
--   * reveals in main.lua: a refused card door that sends the card home, a
--     card let go back over the hand strip, an accepted spell cast (the card
--     is public once cast).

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

describe("S193 S2B 2.1: hidden cards in main.lua", function()
    local hidden -- guid -> last setHiddenFrom argument
    local hand_objects -- colour -> list
    local resolved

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
                    return hand_objects[c] or {}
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
        c.setHiddenFrom = function(list)
            hidden[guid] = list
        end
        if owner then
            Bridge._card_owners[guid] = owner
        end
        return c
    end

    before_each(function()
        State.init()
        Events.reset()
        Placement.reset()
        State.placement.stage = "done"
        State.players.player1.color = "Red"
        State.players.player2.color = "Blue"
        State.players.player1.hand = { "Unmake" }
        State.players.player2.hand = { "Retribution" }
        hidden, hand_objects, resolved = {}, {}, {}
        _G.printToAll = function() end
        _G.printToColor = function() end
        UI_Decision.resolve = function(p)
            table.insert(resolved, p)
        end
        UI_Decision.show_deploy_confirm = function() end
        Bridge.move_card_to_hand = function()
            return true
        end
        Bridge.capture_spell_drop = function() end
        seat({ "Red", "Blue" })
        State.set_hot_seat(false)
    end)

    after_each(function()
        State.set_hot_seat(true)
    end)

    describe("onObjectPickUp", function()
        it("online: the owner picking its own hand card hides it from the opponent", function()
            onObjectPickUp("Red", card("c1", "Unmake", "player1"))
            -- S193 review R-H4: hidden from every colour but the owner's (spectators too).
            assert.are.same(Bridge._colours_except("Red"), hidden.c1)
        end)

        it("does not hide a card the picker does not own", function()
            onObjectPickUp("Blue", card("c1", "Unmake", "player1"))
            assert.is_nil(hidden.c1)
        end)

        it("does not hide a card not in the owner's logical hand (a seeker, a deployed card)", function()
            State.players.player1.seeker_card = "Sigrith Andravos"
            onObjectPickUp("Red", card("s1", "Sigrith Andravos", "player1"))
            assert.is_nil(hidden.s1)
        end)

        it("does not hide an untagged card (no engine ownership evidence)", function()
            onObjectPickUp("Red", card("c9", "Unmake"))
            assert.is_nil(hidden.c9)
        end)

        it("hot seat: never hides (unchanged)", function()
            State.set_hot_seat(true)
            onObjectPickUp("Red", card("c1", "Unmake", "player1"))
            assert.is_nil(hidden.c1)
        end)

        it("a nil colour never hides", function()
            onObjectPickUp(nil, card("c1", "Unmake", "player1"))
            assert.is_nil(hidden.c1)
        end)

        it("does not touch a standee", function()
            local s = _tts_mock.make_object({ guid = "st", type = "Generic" })
            s.setHiddenFrom = function(list)
                hidden.st = list
            end
            onObjectPickUp("Red", s)
            assert.is_nil(hidden.st)
        end)
    end)

    describe("reveals", function()
        it("a refused deploy drop going home is revealed", function()
            State.current_phase = "deploy"
            State.pending_decision = { type = "deploy_select", player_key = "player1" }
            local c = card("c1", "Unmake", "player1")
            onObjectPickUp("Red", c)
            -- S193 review R-H4: hidden from every colour but the owner's.
            assert.are.same(Bridge._colours_except("Red"), hidden.c1)
            onObjectDrop("Red", c) -- a swift is not a unit: refused, sent home
            assert.are.same({}, hidden.c1)
        end)

        -- S193 review R-H1: the door no longer reveals a card it sends to a
        -- hand; Bridge.move_card_to_hand (stubbed here) keeps the hide for the
        -- flight and lifts it on landing (spec/s193_sticky_online_spec.lua).
        it("a 'not your card' drop sent to its owner is NOT revealed by the door", function()
            State.current_phase = "action"
            State.pending_decision = { type = "action_choose_action", player_key = "player2" }
            local c = card("c1", "Unmake", "player1")
            Bridge._hidden_card_guids.c1 = true
            onObjectDrop("Red", c)
            assert.is_nil(hidden.c1)
        end)

        it("a card let go back over its hand strip is revealed", function()
            State.current_phase = "action"
            State.pending_decision = { type = "action_choose_action", player_key = "player1" }
            local c = card("c1", "Unmake", "player1")
            onObjectPickUp("Red", c)
            hand_objects.Red = { c }
            onObjectDrop("Red", c)
            assert.are.same({}, hidden.c1)
            assert.are.equal(0, #resolved, "still not a play")
        end)

        -- S193 review R-H2a: the drop door no longer reveals (the cast is not
        -- validated yet); the accepted cast or the pile reveals it (stage F4).
        it("an action-phase cast drop is NOT revealed by the drop door itself", function()
            State.current_phase = "action"
            State.pending_decision = { type = "action_choose_action", player_key = "player1" }
            local c = card("c1", "Unmake", "player1")
            onObjectPickUp("Red", c)
            onObjectDrop("Red", c)
            assert.are.equal(1, #resolved)
            assert.is_not_nil(hidden.c1)
            assert.are_not.same({}, hidden.c1)
        end)

        it("hot seat: no reveal call on a card the engine never hid", function()
            State.set_hot_seat(true)
            State.current_phase = "deploy"
            State.pending_decision = { type = "deploy_select", player_key = "player1" }
            local c = card("c1", "Unmake", "player1")
            onObjectDrop("Red", c)
            assert.is_nil(hidden.c1)
        end)
    end)
end)
