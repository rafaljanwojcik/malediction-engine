-- S193 stage S3 (online fix 2.1): the deploy and equip confirms end the online
-- hide main.lua puts on a card picked up out of its owner's hand. A confirmed
-- unit or attachment is public on the table; a deploy returned with "cancel"
-- goes home. Online the card is shown to everyone again; in hot seat nothing
-- was hidden and nothing is touched.
require("spec.tts_mock")
require("lua.config")
require("lua.cards")
require("lua.state")
require("lua.events")
require("lua.bridge")
require("lua.ui")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    pcall(UI_Decision.reset_pending_confirms)
    _tts_mock.restore()
end)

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

describe("S193 2.1: the confirm dialogs reveal a hidden card", function()
    local calls, card, resolved

    before_each(function()
        State.init()
        Bridge._hidden_card_guids = {}
        calls = {}
        card = _tts_mock.make_object({
            guid = "card01",
            setHiddenFrom = function(list)
                table.insert(calls, list)
            end,
        })
        _G.getObjectFromGUID = function(g)
            return g == "card01" and card or nil
        end
        _G.CARD_DB = {
            RevealUnit = { card_type = "unit", echo_cost = 3 },
            RevealSeeker = { card_type = "seeker", echo_cost = 0 },
            RevealItem = { card_type = "attachment", echo_cost = 2 },
        }
        State.units.u_target = { owner = "player1", card_name = "RevealUnit", attachments = {} }
        resolved = nil
        UI_Decision.resolve = function(choice)
            resolved = choice
        end
        -- The cancel routes move the card; keep them inert here (the
        -- bridge's own placers are covered by s193_bridge_reveals_spec).
        Bridge.return_bid_card_to_hand = function() end
        Bridge.move_card_to_seeker_zone = function() end
    end)

    local function hidden_then(fn)
        Bridge.hide_card_from_opponent(card, "player1")
        calls = {}
        fn()
        return calls
    end

    local CASES = {
        {
            "deploy confirm",
            function()
                UI_Decision.show_deploy_confirm("player1", "RevealUnit", card, { 0, 1, 0 })
                UI_Decision.resolve_deploy_confirm("confirm")
                assert.are.equal(card, resolved and resolved.card_obj, "PRECONDITION: the deploy was forwarded")
            end,
        },
        {
            "deploy cancel (a unit back to the hand)",
            function()
                UI_Decision.show_deploy_confirm("player1", "RevealUnit", card, { 0, 1, 0 })
                UI_Decision.resolve_deploy_confirm("cancel")
            end,
        },
        {
            "deploy cancel (a seeker back to its slot)",
            function()
                UI_Decision.show_deploy_confirm("player1", "RevealSeeker", card, { 0, 1, 0 })
                UI_Decision.resolve_deploy_confirm("cancel")
            end,
        },
        {
            "equip confirm",
            function()
                UI_Decision.show_equip_confirm("player1", "RevealItem", "u_target", card)
                UI_Decision.resolve_equip_confirm("confirm")
                assert.are.equal("RevealItem", resolved and resolved.card_name, "PRECONDITION: the equip was forwarded")
            end,
        },
    }

    for _, case in ipairs(CASES) do
        local label, fn = case[1], case[2]

        it("online: " .. label .. " shows the card to everyone", function()
            mode(true)
            local made = hidden_then(fn)
            assert.is_true(#made >= 1, "setHiddenFrom was called")
            assert.are.same({}, made[#made])
            assert.is_nil(Bridge._hidden_card_guids.card01)
        end)

        it("hot seat: " .. label .. " touches nothing", function()
            mode(false)
            local made = hidden_then(fn)
            assert.are.equal(0, #made)
        end)
    end

    it("a confirm with no card object (the click path) and a Bridge without reveal_card never throw", function()
        mode(true)
        UI_Decision.show_equip_confirm("player1", "RevealItem", "u_target", nil)
        assert.has_no.errors(function()
            UI_Decision.resolve_equip_confirm("confirm")
        end)
        Bridge.reveal_card = nil
        UI_Decision.show_deploy_confirm("player1", "RevealUnit", card, { 0, 1, 0 })
        assert.has_no.errors(function()
            UI_Decision.resolve_deploy_confirm("confirm")
        end)
    end)
end)
