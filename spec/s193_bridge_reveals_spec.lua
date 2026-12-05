-- S193 stage S3 (online fix 2.1 + B17): the bridge ends the online hide.
--
-- main.lua hides a card picked up out of its owner's hand from the opponent
-- (Bridge.hide_card_from_opponent, setHiddenFrom({opponent})). Every bridge
-- placer that takes such a card somewhere public or home must clear it again:
-- the bid reveal, a bid card going home or to the banish, any return to a
-- hand, any pile (discard / banish), a deployed unit's card, an equipped
-- attachment, a seeker going home. Online it clears; in hot seat the hide was
-- never made, and the reveal must touch nothing.
--
-- B17: the reactive-swift discard listener goes through the retry, so a card
-- still flying back into the hand when the discard runs is taken on a later
-- tick instead of being left in the hand bar.

require("config")
require("cards")
require("state")
require("events")
require("bridge")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.wait_reset()
    _tts_mock.restore()
end)

---Seat both colours and turn hot seat off (online), or leave one seated.
---@param is_online boolean
local function mode(is_online)
    local set = is_online and { Red = true, Blue = true } or { Red = true }
    local players = {}
    for _, c in ipairs({ "Red", "Blue", "White", "Grey" }) do
        players[c] = { color = c, seated = set[c] == true }
    end
    _G.Player = players
    State.hot_seat = not is_online
end

describe("S193 2.1: bridge placers reveal a hidden card", function()
    local calls, card, objects

    before_each(function()
        State.init()
        Bridge._hidden_card_guids = {}
        Bridge._bid_card_objects = { player1 = nil, player2 = nil }
        calls = {}
        card = _tts_mock.make_object({
            guid = "card01",
            setHiddenFrom = function(list)
                table.insert(calls, list)
            end,
        })
        objects = {
            card01 = card,
            hz1 = _tts_mock.make_object({
                guid = "hz1",
                getPosition = function()
                    return { x = 10, y = 1, z = -30 }
                end,
                getObjects = function()
                    return {}
                end,
            }),
        }
        _G.getObjectFromGUID = function(g)
            return objects[g]
        end
        Bridge._hand_zone_guids = { player1 = "hz1", player2 = "hz2" }
    end)

    ---Hide `card` the way main.lua does on a pickup, then run `fn`.
    ---Returns the setHiddenFrom calls `fn` made.
    local function hidden_then(fn)
        Bridge.hide_card_from_opponent(card, "player1")
        calls = {}
        fn()
        return calls
    end

    local CASES = {
        {
            "the bid reveal (each card turned up)",
            function()
                Bridge._bid_card_objects.player1 = card
                Bridge.reveal_bid_cards()
            end,
        },
        {
            "a bid card returned to the hand",
            function()
                Bridge.return_bid_card_to_hand("player1", card)
            end,
        },
        {
            "a bid card sent to the banish pile",
            function()
                Bridge.banish_bid_card("player1", card)
            end,
        },
        {
            "any engine return to a hand (_place_card_obj_in_hand)",
            function()
                Bridge._place_card_obj_in_hand("player1", card, "card01")
            end,
        },
        {
            "move_card_to_hand",
            function()
                Bridge.move_card_to_hand("player1", "card01")
            end,
        },
        {
            "the discard pile (move_card_to_discard, every cast / discard / mill)",
            function()
                Bridge.move_card_to_discard("player1", "card01")
            end,
        },
        {
            "the banish pile (move_card_to_banish)",
            function()
                Bridge.move_card_to_banish("player1", "card01")
            end,
        },
        {
            "a seeker sent home to its zone slot",
            function()
                Bridge.move_card_to_seeker_zone("player1", "card01")
            end,
        },
        {
            "an attachment docked on its bearer",
            function()
                State.units.u1 = { owner = "player1", position = { 2, 1, 2 }, attachments = { "X" } }
                Bridge.move_card_to_attachment_slot("u1", "card01", 1)
            end,
        },
        {
            "an attachment discarded from its dock",
            function()
                Bridge.move_attachment_card_to_discard("player1", "X", { 2, 1, 2 }, "card01")
            end,
        },
        {
            "a deployed unit's card parked in the row (place_unit)",
            function()
                State.deploy_state = {
                    staged = {
                        player1 = { { card_name = "Citadel Crossbowman", card_guid = "card01" } },
                        player2 = {},
                    },
                }
                Bridge.validate_placement = function()
                    return true
                end
                local r = Bridge.place_unit("player1", 1, { 3, 1, 3 }, nil)
                assert.is_true(r.valid, "PRECONDITION: the deploy went through")
            end,
        },
    }

    for _, case in ipairs(CASES) do
        local label, fn = case[1], case[2]

        it("online: " .. label .. " clears the hide", function()
            mode(true)
            local made = hidden_then(fn)
            assert.is_true(#made >= 1, "setHiddenFrom was called")
            assert.are.same({}, made[#made], "the last call shows the card to everyone")
            assert.is_nil(Bridge._hidden_card_guids.card01, "the hide is no longer tracked")
        end)

        it("hot seat: " .. label .. " touches nothing", function()
            mode(false)
            local made = hidden_then(fn)
            assert.are.equal(0, #made, "no setHiddenFrom in hot seat")
        end)
    end

    it("a reveal that throws never stops the placement", function()
        mode(true)
        Bridge.hide_card_from_opponent(card, "player1")
        card.setHiddenFrom = function()
            error("stale handle")
        end
        local moved = false
        card.setPositionSmooth = function()
            moved = true
        end
        assert.is_true(Bridge._place_card_obj_in_hand("player1", card, "card01"))
        assert.is_true(moved)
    end)
end)

describe("S193 B17: the reactive-swift discard retries a card still flying home", function()
    local hand, moved

    local function swift_card(guid)
        return _tts_mock.make_object({
            guid = guid,
            getName = function()
                return "Neutralizing Ward"
            end,
            setPositionSmooth = function()
                moved[#moved + 1] = guid
            end,
        })
    end

    before_each(function()
        State.init()
        State.players.player1.color = "Red"
        Bridge._hand_discards_in_flight = {}
        Bridge._hand_arrival_seq = {}
        Bridge._pending_spell_drop = nil
        hand, moved = {}, {}
        _G.Player = setmetatable({}, {
            __index = function(_, color)
                return {
                    color = color,
                    getHandObjects = function()
                        return hand
                    end,
                }
            end,
        })
        _G.getObjectFromGUID = function(g)
            for _, c in ipairs(hand) do
                if c.getGUID() == g then
                    return c
                end
            end
            return nil
        end
        _tts_mock.wait_time_defer(true)
    end)

    it("the card is not in the hand zone yet: a later try takes it", function()
        Bridge._on_card_discarded_reactive_swift({
            player_key = "player1",
            card_name = "Neutralizing Ward",
            source = "reactive_swift",
        })
        assert.are.equal(0, #moved, "first try: the hand zone does not list the card yet")
        assert.is_true(_tts_mock.wait_time_pending() >= 1, "a retry is scheduled")

        -- The card lands in the hand bar (the zone re-reads on a physics tick).
        hand[1] = swift_card("sw01")
        _tts_mock.wait_time_step()
        assert.are.same({ "sw01" }, moved, "the retry sent the physical card to the discard")
        for _ = 1, 6 do
            _tts_mock.wait_time_step()
        end
        assert.are.same({ "sw01" }, moved, "a hit stops the retries: the card moved once")
    end)

    it("a card already in the hand still goes at once", function()
        hand[1] = swift_card("sw02")
        Bridge._on_card_discarded_reactive_swift({
            player_key = "player1",
            card_name = "Neutralizing Ward",
            source = "reactive_swift",
        })
        assert.are.same({ "sw02" }, moved)
        for _ = 1, 6 do
            _tts_mock.wait_time_step()
        end
        assert.are.same({ "sw02" }, moved, "no retry after a hit")
    end)

    it("other sources still move nothing", function()
        hand[1] = swift_card("sw03")
        Bridge._on_card_discarded_reactive_swift({
            player_key = "player1",
            card_name = "Neutralizing Ward",
            source = "spell_played",
        })
        assert.are.equal(0, #moved)
        assert.are.equal(0, _tts_mock.wait_time_pending())
    end)
end)
