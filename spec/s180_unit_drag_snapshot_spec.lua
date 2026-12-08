-- S180: the Dimension Breach / Mind Harvest own-standee drag ships nothing new
-- to the agent bridge -- the S179 snapshot spec, for the two free slots. The
-- drag record and hand-off (which name the chosen card and its model's GUID)
-- live on Spells, which the snapshot never ships, and the free holder carries
-- no field it did not carry before.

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
require("effects.mystic_reverberation")
require("effects.necrophage")
require("effects.convoke")
require("effects.pack_spells_a")
require("effects.pack_spells_b")
require("effects.nartak_spells")
require("effects.jonru_spells")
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
require("agent_view")
require("agent_link")
require("agent_snapshot")

local SN = AgentSnapshot

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    Spells._unit_drag = nil
    Spells._unit_handoff = nil
    State.pending_decision = nil
    State.current_activation = nil
    Phases._pending_position_spell = nil
    Phases._action_mode = nil
    _tts_mock.restore()
end)

local CHOSEN = "Armored Revenant"

for _, case in ipairs({
    { spell = "Dimension Breach", seat = "player1", other = "player2", guid = "zzS180dbmodel", x = 16.5, z = -17 },
    { spell = "Mind Harvest", seat = "player2", other = "player1", guid = "zzS180mhmodel", x = -16.5, z = 17 },
}) do
    describe("S180 the agent snapshot during " .. case.spell .. "'s drag prompt", function()
        before_each(function()
            State.init()
            State.current_phase = "action"
            State.round = 1
            State.players.player1.echo = 30
            State.players.player2.echo = 30
            Events.reset()
            EffectRegistry.reset()
            Engagement.reset()
            Spells.reset()
            State._decision_auto_resolver = nil
            State._on_pending_decision = nil
            local world = {}
            local rec =
                { pos = { case.x, 1.1, case.z }, notes = string.format("origin:%.3f,1.100,%.3f", case.x, case.z) }
            world[1] = _tts_mock.make_object({
                guid = case.guid,
                type = "Generic",
                getName = function()
                    return CHOSEN
                end,
                getGMNotes = function()
                    return rec.notes or ""
                end,
                setGMNotes = function(n)
                    rec.notes = n
                end,
                getPosition = function()
                    return { x = rec.pos[1], y = rec.pos[2], z = rec.pos[3] }
                end,
            })
            _G.getAllObjects = function()
                return world
            end
            Bridge.show_spell_target_buttons = function() end
            Bridge.clear_unit_buttons = function() end
            State.add_test_unit({ unit_id = "caster", owner = "player1", position = { 0, 1, 0 } })
            State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
            State.active_player = "player1"
            Actions.begin_activation("caster")
            if case.spell == "Dimension Breach" then
                State.players.player1.hand = { "Dimension Breach", CHOSEN }
            else
                State.players.player1.hand = { "Mind Harvest" }
                State.players.player2.hand = { CHOSEN }
            end
            Phases._action_spell("player1", case.spell, nil)
            State.resolve_decision({ card_name = CHOSEN })
            assert.are.equal("action_select_spell_slot_position", State.pending_decision.type)
            assert.is_not_nil(Spells._unit_drag, "the drag is armed (a human seat)")
            assert.are.equal(case.guid, Spells._unit_drag.standee_guid)
        end)

        it("neither seat's capture names the model or a drag record", function()
            for _, seat in ipairs({ "player1", "player2" }) do
                local t = SN.capture({ seat = seat, facts = false })
                assert.is_nil(t:find(case.guid, 1, true), seat .. ": the model's GUID ships")
                assert.is_nil(t:find("_unit_drag", 1, true), seat)
                assert.is_nil(t:find("standee_guid", 1, true), seat)
            end
        end)

        if case.spell == "Dimension Breach" then
            it("the other seat's capture does not name the chosen card", function()
                local t = SN.capture({ seat = case.other, facts = false })
                assert.is_nil(t:find(CHOSEN, 1, true))
            end)
        end

        it("with a hand-off open, still nothing (and no unruled field)", function()
            Spells._unit_handoff =
                { pk = "player1", owner = case.seat, spell = case.spell, card_name = CHOSEN, guid = case.guid }
            SN.unruled = {}
            for _, seat in ipairs({ "player1", "player2" }) do
                local t = SN.capture({ seat = seat, facts = false })
                assert.is_nil(t:find(case.guid, 1, true), seat)
                assert.is_nil(t:find("_unit_handoff", 1, true), seat)
            end
            assert.are.same({}, SN.unruled)
        end)
    end)
end
