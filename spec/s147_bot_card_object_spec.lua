-- S147 -- found by a live check on 2026-11-17: a bot that deployed two Warfront
-- Commanders in one deploy phase bound BOTH units to the same physical card
-- (`unit.card_guid`), and the second copy's card stayed in its hand zone.
-- Bridge.stage_unit leaves a staged card where it is (a human dragged it out of
-- the hand; a bot's card is still IN the hand zone), so Bot.find_card_object
-- returned the first copy again for the second stage. The fix: the lookup
-- skips a hand card that is already staged or already bound to a unit.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("phases")
require("bidding")
require("movement")
require("geometry")
require("engagement")
require("combat")
require("effects.templates")
require("effects.resolution")
require("actions")
require("endgame")
require("effects.spells")
require("effects.spells_swift")
require("effects.legacies")
require("effects.skills")
require("terrain")
require("placement")
require("hud_compat")
require("bridge")
require("ui")
require("setup")
require("setup_compat")
require("flow")
require("test_harness")
require("main")
require("bot")

local COMMANDER = "Warfront Commander"

local function card_obj(guid, name)
    return {
        getGUID = function()
            return guid
        end,
        getName = function()
            return name
        end,
        getData = function()
            return nil
        end,
    }
end

describe("S147 Bot.find_card_object skips a card that is already spoken for", function()
    local saved_player
    local hand

    before_each(function()
        State.reset_to_test_state()
        saved_player = _G.Player
        hand = { card_obj("c1", COMMANDER), card_obj("c2", COMMANDER) }
        _G.Player = setmetatable({}, {
            __index = function()
                return {
                    getHandObjects = function()
                        return hand
                    end,
                }
            end,
        })
        State.deploy_state = nil
    end)

    after_each(function()
        _G.Player = saved_player
        State.deploy_state = nil
    end)

    it("PRECONDITION: with nothing staged the first copy is found", function()
        local o = Bot.find_card_object("player2", COMMANDER)
        assert.are.equal("c1", o.getGUID())
    end)

    it("a copy already STAGED this deploy phase is skipped: the second stage gets the second card", function()
        State.deploy_state = { staged = { player2 = { { card_name = COMMANDER, card_guid = "c1" } } } }
        local o = Bot.find_card_object("player2", COMMANDER)
        assert.are.equal("c2", o.getGUID())
    end)

    it("a copy already bound to a unit in play is skipped", function()
        State.add_test_unit({ unit_id = "u1", owner = "player2", card_name = COMMANDER })
        State.units.u1.card_guid = "c1"
        local o = Bot.find_card_object("player2", COMMANDER)
        assert.are.equal("c2", o.getGUID())
    end)

    it("both copies spoken for: nothing is found (never a card that belongs to a unit)", function()
        State.deploy_state = { staged = { player2 = { { card_name = COMMANDER, card_guid = "c1" } } } }
        State.add_test_unit({ unit_id = "u1", owner = "player2", card_name = COMMANDER })
        State.units.u1.card_guid = "c2"
        assert.is_nil(Bot.find_card_object("player2", COMMANDER))
    end)

    it("the OTHER seat's staged list does not hide this seat's card", function()
        State.deploy_state = { staged = { player1 = { { card_name = COMMANDER, card_guid = "c1" } } } }
        local o = Bot.find_card_object("player2", COMMANDER)
        assert.are.equal("c1", o.getGUID())
    end)
end)
