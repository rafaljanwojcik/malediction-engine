-- Phase 2H-41: position-picker UI for Teleport-style skills
-- Tests that when a position-filter skill (e.g. Teleport) is activated
-- without a destination, the engine enters skill_pick_position mode and
-- the next standee drop is consumed as the destination instead of a move.

require("config")
require("cards")
require("state")
require("events")
require("movement")
require("geometry")
require("engagement")
require("hud_compat")
require("combat")
require("effects.registry")
require("effects.stat_mods")
require("effects.templates")
require("actions")
require("effects.spells")
require("effects.resolution")
require("effects.spells_swift")
require("effects.skills")
require("terrain")
require("phases")
require("bridge")
require("ui")

-- Stub Setup before main loads
_G.Setup = _G.Setup or {}
_G.Setup.init_ui = _G.Setup.init_ui or function()
    return ""
end
_G.Setup.populate_decks_from_table = _G.Setup.populate_decks_from_table or function() end

require("main")

local function make_unit(uid, owner, opts)
    opts = opts or {}
    State.units[uid] = {
        guid = opts.guid or ("guid_" .. uid),
        card_name = opts.card_name or uid,
        owner = owner,
        position = opts.position or { x = 0, y = 1, z = 0 },
        exhausted = false,
        health = opts.health or 10,
        max_health = opts.max_health or 10,
        conditions = {},
        attachments = {},
        deployed_this_round = false,
        stats = opts.stats or { acc = 3, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 10 },
        skills = opts.skills or { { name = "Teleport", level = 1 } },
    }
    EffectRegistry.register_unit_skills(uid)
    return uid
end

-- Test isolation. busted insulates spec FILES from one another but not the
-- individual tests inside a file, and every engine module is a mutable _G
-- table. Without these two hooks a stub left on Combat/Bridge/State/... by one
-- test survives into every later test in this file, and `busted
-- --shuffle-tests` goes red on most seeds. Contract: spec/tts_mock.lua.
before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("Phases position picker (Teleport)", function()
    before_each(function()
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        Phases._action_mode = nil
        Phases._pending_position_skill = nil
        State._decision_auto_resolver = nil
    end)

    after_each(function()
        Phases._action_mode = nil
        Phases._pending_position_skill = nil
    end)

    -- ============================================================
    -- _action_skill enters skill_pick_position mode
    -- ============================================================

    it("_action_skill with Teleport + no targets enters skill_pick_position mode", function()
        make_unit("tp_unit", "player1", { guid = "tp_guid" })
        Actions.begin_activation("tp_unit")

        Phases._action_skill("tp_unit", "Teleport")

        assert.are.equal("skill_pick_position", Phases._action_mode)
        assert.is_not_nil(State.pending_decision)
        assert.are.equal("action_select_skill_position", State.pending_decision.type)
        assert.are.equal("tp_unit", State.pending_decision.context.unit_id)
        assert.are.equal("Teleport", State.pending_decision.context.skill_name)
        assert.is_not_nil(Phases._pending_position_skill)
        assert.are.equal("tp_unit", Phases._pending_position_skill.unit_id)
        assert.are.equal("Teleport", Phases._pending_position_skill.skill_name)
    end)

    -- ============================================================
    -- Standee drop in skill_pick_position mode → teleport resolves
    -- ============================================================

    it("standee drop in skill_pick_position mode teleports unit to drop position", function()
        make_unit("tp_unit", "player1", { guid = "tp_guid", position = { x = 0, y = 1, z = 0 } })
        Actions.begin_activation("tp_unit")
        local starting_ap = Actions.get_current_ap()

        Phases._action_skill("tp_unit", "Teleport")
        assert.are.equal("skill_pick_position", Phases._action_mode)

        local mock_obj = _tts_mock.make_object({
            guid = "tp_guid",
            type = "Figurine",
        })
        mock_obj.getGUID = function()
            return "tp_guid"
        end
        mock_obj.getPosition = function()
            return { x = 12, y = 1, z = -8 }
        end

        onObjectDrop("Red", mock_obj)

        -- A3 (S22 carry-over): Movement.teleport_unit now leaves the unit's
        -- position array-indexable.
        assert.are.equal(12, State.units["tp_unit"].position[1])
        assert.are.equal(-8, State.units["tp_unit"].position[3])
        assert.are.equal(starting_ap - 2, Actions.get_current_ap())
        assert.is_nil(Phases._action_mode)
        assert.is_nil(Phases._pending_position_skill)
    end)

    -- ============================================================
    -- Standee drop fires on_move_resolved with force_type = "teleport"
    -- ============================================================

    it("position-pick drop fires on_move_resolved with force_type=teleport", function()
        make_unit("tp_unit", "player1", { guid = "tp_guid", position = { x = 0, y = 1, z = 0 } })
        Actions.begin_activation("tp_unit")

        local move_events = {}
        Events.on("on_move_resolved", function(data)
            table.insert(move_events, data)
        end, { source = "test" })

        Phases._action_skill("tp_unit", "Teleport")
        local mock_obj = _tts_mock.make_object({ guid = "tp_guid", type = "Figurine" })
        mock_obj.getGUID = function()
            return "tp_guid"
        end
        mock_obj.getPosition = function()
            return { x = 5, y = 1, z = 5 }
        end
        onObjectDrop("Red", mock_obj)

        assert.are.equal(1, #move_events)
        assert.are.equal("tp_unit", move_events[1].unit_id)
        assert.are.equal("teleport", move_events[1].force_type)
    end)

    -- ============================================================
    -- Cancel restores state without spending AP
    -- ============================================================

    it("cancel in skill_pick_position mode clears mode and refunds (AP unchanged)", function()
        make_unit("tp_unit", "player1", { guid = "tp_guid", position = { x = 3, y = 1, z = 4 } })
        Actions.begin_activation("tp_unit")
        local starting_ap = Actions.get_current_ap()
        local origin = { x = 3, y = 1, z = 4 }
        State.units["tp_unit"].position = origin

        Phases._action_skill("tp_unit", "Teleport")
        assert.are.equal("skill_pick_position", Phases._action_mode)

        UI_Decision.resolve("cancel")

        assert.is_nil(Phases._action_mode)
        assert.is_nil(Phases._pending_position_skill)
        -- AP unspent — use_skill never ran.
        assert.are.equal(starting_ap, Actions.get_current_ap())
        -- Unit didn't move.
        assert.are.equal(3, State.units["tp_unit"].position.x)
        assert.are.equal(4, State.units["tp_unit"].position.z)
    end)

    -- ============================================================
    -- Dropping the wrong unit in skill_pick_position mode is a no-op
    -- ============================================================

    it("dropping a non-activated unit in skill_pick_position mode snaps back, no resolve", function()
        make_unit("tp_unit", "player1", { guid = "tp_guid", position = { x = 0, y = 1, z = 0 } })
        make_unit("other_unit", "player1", { guid = "other_guid", position = { x = 5, y = 1, z = 5 } })
        Actions.begin_activation("tp_unit")

        Phases._action_skill("tp_unit", "Teleport")

        local mock_obj = _tts_mock.make_object({ guid = "other_guid", type = "Figurine" })
        mock_obj.getGUID = function()
            return "other_guid"
        end
        local snap_called = false
        mock_obj.setPositionSmooth = function()
            snap_called = true
        end
        mock_obj.getPosition = function()
            return { x = 9, y = 1, z = 9 }
        end

        onObjectDrop("Red", mock_obj)

        -- tp_unit didn't move; we're still in pick mode.
        assert.are.equal(0, State.units["tp_unit"].position.x)
        assert.are.equal("skill_pick_position", Phases._action_mode)
        assert.is_true(snap_called)
    end)
end)
