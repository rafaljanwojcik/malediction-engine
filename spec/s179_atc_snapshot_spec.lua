-- S180: names amended only -- the drag machinery was generalised to Dimension Breach and Mind Harvest
-- (Spells._reinforcement_drag/_handoff -> _unit_drag/_unit_handoff, reinforcement_drag -> unit_drag, the tag
-- ';reinforce:pending' -> ';deploy:pending', still swept). Behaviour asserted here is unchanged.
-- S179: Answer the Call's own-standee drag ships nothing new to the agent
-- bridge. The card a human chose from the hand stays hidden from the other seat
-- until the spell resolves, and the drag record / hand-off (which name it and
-- its model's GUID) live on Spells, which the snapshot never ships.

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
    Bridge._reinforcement_ring = nil
    State.pending_decision = nil
    State.current_activation = nil
    Phases._pending_position_spell = nil
    Phases._action_mode = nil
    _tts_mock.restore()
end)

describe("S179 the agent snapshot during Answer the Call's drag prompt", function()
    local CHOSEN = "Armored Revenant"
    local GUID = "zzS179dragged"

    before_each(function()
        State.init()
        State.current_phase = "action"
        State.round = 1
        State.players.player1.echo = 30
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Spells.reset()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
        local world = {}
        local function place(guid, name, pos, notes)
            local rec = { pos = pos, notes = notes }
            local o = _tts_mock.make_object({
                guid = guid,
                type = "Generic",
                getName = function()
                    return name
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
            world[#world + 1] = o
        end
        place(GUID, CHOSEN, { 16.5, 1.1, -17 }, "origin:16.500,1.100,-17.000")
        _G.getAllObjects = function()
            return world
        end
        Bridge.show_spell_target_buttons = function() end
        Bridge.clear_unit_buttons = function() end
        State.add_test_unit({ unit_id = "caster", owner = "player1", position = { 0, 1, 0 } })
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        State.active_player = "player1"
        Actions.begin_activation("caster")
        State.add_test_unit({ unit_id = "atc_ally", owner = "player1", position = { 10, 1, 0 } })
        State.add_test_unit({ unit_id = "atc_enemy", owner = "player2", position = { 10.5, 1, 0 } })
        Engagement.update()
        State.players.player1.hand = { "Answer the Call", CHOSEN }
        Phases._action_spell("player1", "Answer the Call", nil)
        State.resolve_decision({ card_name = CHOSEN })
        State.resolve_decision({ target_id = "atc_ally" })
        assert.are.equal("action_select_spell_slot_position", State.pending_decision.type)
        assert.is_not_nil(Spells._unit_drag, "the drag is armed (a human seat)")
        assert.are.equal(GUID, Spells._unit_drag.standee_guid)
        assert.is_not_nil(Bridge._reinforcement_ring)
    end)

    it("the other seat's capture names neither the chosen card nor its model", function()
        local t = SN.capture({ seat = "player2", facts = false })
        assert.is_nil(t:find(CHOSEN, 1, true), "the chosen card ships to the other seat")
        assert.is_nil(t:find(GUID, 1, true), "the dragged model's GUID ships")
        assert.is_nil(t:find("_unit_drag", 1, true))
    end)

    it("the caster's own capture carries no drag record or hand-off either", function()
        Spells._unit_handoff = { pk = "player1", spell = "Answer the Call", card_name = CHOSEN, guid = GUID }
        local t = SN.capture({ seat = "player1", facts = false })
        assert.is_nil(t:find(GUID, 1, true), "the model's GUID ships")
        assert.is_nil(t:find("_unit_drag", 1, true))
        assert.is_nil(t:find("_unit_handoff", 1, true))
        assert.is_nil(t:find("standee_guid", 1, true))
    end)

    it("the ring ships as the ally's id only, under its rule (no unruled field)", function()
        SN.unruled = {}
        local t = SN.capture({ seat = "player2", facts = false })
        assert.truthy(t:find("_reinforcement_ring", 1, true), "the ring field ships (public)")
        local g = SN.decode(t)
        local sk = {}
        for _, k in ipairs(g.skipped and g.skipped.Bridge or {}) do
            sk[k] = true
        end
        assert.is_nil(sk._reinforcement_ring, "not withheld for want of a rule")
        assert.are.same({}, SN.unruled)
    end)
end)
