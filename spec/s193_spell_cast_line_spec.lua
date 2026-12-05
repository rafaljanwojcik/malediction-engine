-- S193 (online test 2026-12-05, item 6.6): a spell leaves a public chat line
-- when it resolves -- "<Seat> casts <card> on <target>." (Healing Light left
-- none, R35.)
--
-- What the line may name: the spell (it was played, it is public) and the
-- UNITS it was cast on (on the board, public). Never a card-name target: those
-- come out of a hand or a deck (Mind Harvest, Call the Fallen, the tutors) and
-- may still be hidden. A countered cast already has its own "is cancelled"
-- line, and a REACTIVE swift keeps its own wording (spells_swift.lua: the
-- counter line, Retribution's line; the damage wards are read off the damage),
-- so neither gets this one. Bids are not spells and never reach
-- on_spell_resolved.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("movement")
require("engagement")
require("hud_compat")
require("combat")
require("effects.templates")
require("actions")
require("effects.spells")
require("effects.resolution")
require("effects.spells_swift")
require("bridge")
require("phases")

describe("S193 6.6 -- the spell cast line", function()
    local chat

    before_each(function()
        _tts_mock.snapshot()
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        SpellsSwift.reset()
        State.players.player1.color = "Red"
        State.players.player2.color = "Blue"
        chat = {}
        _G.printToAll = function(msg)
            chat[#chat + 1] = tostring(msg)
        end
    end)

    after_each(function()
        _tts_mock.restore()
    end)

    local function lines_with(fragment)
        local out = {}
        for _, line in ipairs(chat) do
            if line:find(fragment, 1, true) then
                out[#out + 1] = line
            end
        end
        return out
    end

    it("a real Healing Light names the seat, the card and the unit, once", function()
        State.add_test_unit({ unit_id = "ally1", owner = "player1", card_name = "Sigrith Andravos", max_health = 18 })
        State.units.ally1.health = 10
        EffectRegistry.register_unit_skills("ally1")
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        Actions.begin_activation("ally1")
        State.players.player1.echo = 10
        table.insert(State.players.player1.hand, "Healing Light")

        Spells.play_spell("player1", "Healing Light", { "ally1" }, function() end)

        assert.are.equal(15, State.units.ally1.health, "the heal resolved")
        local got = lines_with(" casts ")
        assert.are.same({ "Red casts Healing Light on Sigrith Andravos." }, got, table.concat(chat, "\n"))
    end)

    it("names units only: a card-name target (possibly hidden) is never printed", function()
        State.add_test_unit({ unit_id = "u1", owner = "player2", card_name = "Tarok Beast" })
        Events.fire("on_spell_resolved", {
            player_key = "player1",
            card_name = "Mind Harvest",
            card_type = "channel",
            targets = { "Secret Unit Card", { x = 1, y = 1, z = 1 } },
            dispatched_targets = { "Secret Unit Card", { x = 1, y = 1, z = 1 } },
            cancelled = false,
        })
        Events.fire("on_spell_resolved", {
            player_key = "player2",
            card_name = "Some Curse",
            card_type = "channel",
            targets = { "u1", "Hidden Card" },
            dispatched_targets = { "u1", "Hidden Card" },
            cancelled = false,
        })
        assert.are.same({ "Red casts Mind Harvest.", "Blue casts Some Curse on Tarok Beast." }, lines_with(" casts "))
        assert.are.same({}, lines_with("Secret Unit Card"))
        assert.are.same({}, lines_with("Hidden Card"))
    end)

    it("joins several unit targets", function()
        State.add_test_unit({ unit_id = "a", owner = "player2", card_name = "Knight" })
        State.add_test_unit({ unit_id = "b", owner = "player2", card_name = "Priest" })
        Events.fire("on_spell_resolved", {
            player_key = "player1",
            card_name = "Chain Bolt",
            card_type = "channel",
            targets = { "a", "b", "a" },
            dispatched_targets = { "a", "b", "a" },
            cancelled = false,
        })
        assert.are.same({ "Red casts Chain Bolt on Knight, Priest." }, lines_with(" casts "))
    end)

    it("says nothing for a countered cast or a reactive swift", function()
        State.add_test_unit({ unit_id = "a", owner = "player2", card_name = "Knight" })
        Events.fire("on_spell_resolved", {
            player_key = "player1",
            card_name = "Countered Thing",
            targets = { "a" },
            cancelled = true,
        })
        Events.fire("on_spell_resolved", {
            player_key = "player2",
            card_name = "Ward of Valcaris",
            card_type = "swift",
            reactive = true,
            targets = { "a" },
            cancelled = false,
        })
        assert.are.same({}, lines_with(" casts "))
    end)

    it("survives Events.reset through Spells.reset (the module-load subscription)", function()
        Events.reset()
        Spells.reset()
        Events.fire("on_spell_resolved", { player_key = "player2", card_name = "Shatter", targets = {} })
        assert.are.same({ "Blue casts Shatter." }, lines_with(" casts "))
    end)
end)
