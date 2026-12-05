-- S193 (online test 2026-12-05):
--   6.2  the red Target buttons were painted on a unit with 0 AP (R14). The menu
--        (Phases._prompt_action) now paints them only when the active unit can
--        pay for an attack (Config.AP_COST_ATTACK) or holds a free one (Single
--        Minded's). The menu's own context.targets list is unchanged.
--   4.2  a charge refused for line of sight now names the first blocker
--        ("no line of sight to target (blocked by X)"). No rules change:
--        Movement.validate_charge keeps its `reason` text and adds `blocked_by`;
--        Movement.charge_refusal_text composes the player-facing line.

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
require("effects.templates")
require("actions")
require("terrain")
require("bridge")
require("phases")

describe("S193 6.2 -- Target buttons only when an attack is affordable", function()
    local painted

    before_each(function()
        _tts_mock.snapshot()
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        painted = {}
        Bridge.show_attack_target_buttons = function(targets, kind)
            painted[#painted + 1] = { targets = targets, kind = kind }
        end
        Bridge.clear_unit_buttons = function() end
        State.add_test_unit({ unit_id = "a", owner = "player1", position = { 0, 1, 0 } })
        State.add_test_unit({ unit_id = "e", owner = "player2", position = { 0.5, 1, 0 } })
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        Actions.begin_activation("a")
    end)

    after_each(function()
        _tts_mock.restore()
    end)

    local function menu()
        Phases._prompt_action({ quiet_point_done = true })
        return State.pending_decision
    end

    it("paints with AP left for an attack", function()
        State.current_activation.ap = Config.AP_COST_ATTACK
        local d = menu()
        assert.are.equal(1, #painted, "the enemy in reach is painted")
        assert.are.equal("e", painted[1].targets[1].unit_id)
        assert.are.equal(1, #d.context.targets)
    end)

    it("does NOT paint at 0 AP, and the menu still lists the target", function()
        State.current_activation.ap = 0
        local d = menu()
        assert.are.equal(0, #painted, "a 0-AP unit gets no Target button")
        assert.are.equal("action_choose_action", d and d.type)
        assert.are.equal(1, #d.context.targets, "context.targets is the menu's own list, unchanged")
    end)

    it("does NOT paint one AP short of an attack", function()
        State.current_activation.ap = Config.AP_COST_ATTACK - 1
        menu()
        assert.are.equal(0, #painted)
    end)

    it("paints at 0 AP while a Single Minded free attack is available", function()
        State.current_activation.ap = 0
        State.current_activation.single_minded = true
        State.current_activation.sm_free_used = false
        State.current_activation.sm_choice = nil
        menu()
        assert.are.equal(1, #painted, "the free attack is affordable")
    end)
end)

describe("S193 4.2 -- a charge refused for line of sight names the first blocker", function()
    before_each(function()
        _tts_mock.snapshot()
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
    end)

    after_each(function()
        _tts_mock.restore()
    end)

    it("a screening unit is named; the reason text itself is unchanged", function()
        State.add_test_unit({ unit_id = "A", owner = "player1", position = { 0, 1, 0 }, stats = { spd = 4 } })
        State.add_test_unit({ unit_id = "T", owner = "player2", position = { 6, 1, 0 } })
        State.add_test_unit({ unit_id = "S", owner = "player2", position = { 3, 1, 0 }, card_name = "Citadel Knight" })
        local v = Movement.validate_charge("A", "T")
        assert.is_false(v.valid)
        assert.are.equal("no line of sight to target", v.reason)
        assert.are.equal("Citadel Knight", v.blocked_by)
        assert.are.equal("no line of sight to target (blocked by Citadel Knight)", Movement.charge_refusal_text(v))
    end)

    it("a terrain piece is named by its card, a nameless one as terrain", function()
        State.add_test_unit({ unit_id = "A", owner = "player1", position = { 0, 1, 0 }, stats = { spd = 4 } })
        State.add_test_unit({ unit_id = "T", owner = "player2", position = { 5, 1, 0 } })
        -- the movement_spec wall: 0.2" x 4" tall at x = 2.5, blocking every line
        local function wall(card_name)
            Terrain.reset()
            local poly = { { 2.4, -2 }, { 2.6, -2 }, { 2.6, 2 }, { 2.4, 2 } }
            Terrain.register_terrain({
                guid = "w1",
                card_name = card_name,
                position = { 2.5, 0, 0 },
                footprint = Geometry.make_footprint({ poly }, { 2.5, 0 }, 0),
                regions = { { kind = "tall", polygon = poly } },
                skills = {},
            })
        end
        wall("Fleshgarden")
        local v = Movement.validate_charge("A", "T")
        assert.is_false(v.valid, "the wall screens every line")
        assert.are.equal("no line of sight to target", v.reason)
        assert.are.equal("Fleshgarden", v.blocked_by)
        wall("")
        v = Movement.validate_charge("A", "T")
        assert.are.equal("terrain", v.blocked_by)
    end)

    it("charge_refusal_text passes any other refusal through untouched", function()
        assert.are.equal(
            "target out of charge range",
            Movement.charge_refusal_text({ reason = "target out of charge range" })
        )
        assert.are.equal(
            "no line of sight to target",
            Movement.charge_refusal_text({ reason = "no line of sight to target" })
        )
        assert.is_nil(Movement.charge_refusal_text(nil))
    end)

    it("the drag charge's refusal line names the blocker", function()
        State.add_test_unit({ unit_id = "A", owner = "player1", position = { 0, 1, 0 }, stats = { spd = 4 } })
        State.add_test_unit({ unit_id = "T", owner = "player2", position = { 6, 1, 0 } })
        State.add_test_unit({ unit_id = "S", owner = "player2", position = { 3, 1, 0 }, card_name = "Citadel Knight" })
        local land = Phases._charge_landing("A", "T", { 5, 1, 0 })
        assert.is_false(land.valid)
        assert.are.equal("no line of sight to target (blocked by Citadel Knight)", land.reason)
    end)

    it("a reactive charge prints the blocker; its result keeps the plain reason", function()
        State.add_test_unit({ unit_id = "A", owner = "player1", position = { 0, 1, 0 }, stats = { spd = 4 } })
        State.add_test_unit({ unit_id = "T", owner = "player2", position = { 6, 1, 0 } })
        State.add_test_unit({ unit_id = "S", owner = "player2", position = { 3, 1, 0 }, card_name = "Citadel Knight" })
        local chat = {}
        _G.printToAll = function(msg)
            chat[#chat + 1] = tostring(msg)
        end
        local got
        Phases.reactive_charge("A", "T", function(r)
            got = r
        end, { label = "Sentinel" })
        assert.are.equal("no line of sight to target", got and got.reason)
        local line = table.concat(chat, "\n")
        assert.is_truthy(line:find("blocked by Citadel Knight", 1, true), line)
    end)
end)
