-- S191: the live move preview stops reading green as soon as the held point is
-- beyond the unit's allowed distance, even where the drop will be accepted and
-- clamped (owner, 2026-12-03: "It should go red as soon as the move crosses the
-- limit, but accept it and clamp it, not show green as if this move was
-- allowed"; then, the same day, three colours: green within range, AMBER beyond
-- the limit but shortened and accepted, red refused).
--
--   B1. Within range: unchanged (green, "Move N" of M"").
--   B2. A basic move held inside the SPD clamp window (up to 0.5" over): amber
--       (Bridge.MOVE_PREVIEW_COLORS.unknown), "Beyond range: the move will stop
--       at 5"", the path ends at the clamped point, and the drop is still
--       accepted and clamped to 5".
--   B3. A capped grant held far beyond its cap: amber, the same line with the
--       cap, the path ends at the cap.
--   B4. A clamped point that is itself refused keeps its refusal (no AP; a
--       stacking clamped point).
--   B5. A hold within the rounding tolerance of the limit stays green.
--   B6. A basic move held well past the clamp window is refused, red, "Too far"
--       (owner, 2026-12-03: a far overshoot is not shortened).
--   B7. Beyond the cap while the route is not searched yet ("checking"): the
--       checking line and grey, no stop point promised.
--   B8. Beyond the cap when the preview's search gave up ("unknown"): the
--       long-detour line, no stop point promised.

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
require("test_harness")
require("main")

local PRISTINE_EVENTS = Events.snapshot()

local SPD5 = "Armored Revenant" -- SPD 5
local SPD8 = "Warden's Lancer" -- SPD 8
local BLOCKER = "Knight of Astaris" -- SPD 5

local said, vector_calls, hint_writes, objects

local function reset_all()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Terrain.reset()
    Placement.reset()
    State.placement.stage = "done"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    Phases._action_mode = nil
    Phases._move_continuation = nil
    Phases._pending_position_skill = nil
    Phases._pending_position_spell = nil
    Phases.reset_reprompt_bounds()
    Bridge._base_radius_cache = {}
    Bridge._movement_range = nil
    Bridge.move_preview_stop()
    State.current_phase = "action"
    State.active_player = "player1"
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    said, vector_calls, hint_writes, objects = {}, {}, {}, {}
    _G.printToAll = function(msg)
        table.insert(said, msg)
    end
    _G.Global.setVectorLines = function(lines)
        table.insert(vector_calls, lines)
    end
    _G.UI.setAttribute = function(id, attr, value)
        if id == "engineHintText" and attr == "text" then
            table.insert(hint_writes, value)
        end
    end
    _G.getObjectFromGUID = function(guid)
        return objects[guid] or _tts_mock.make_object({ guid = guid })
    end
    _tts_mock.wait_time_defer(true)
end)

after_each(function()
    Bridge.move_preview_stop()
    _tts_mock.wait_reset()
    _tts_mock.restore()
end)

---A unit built from its CARD_DB row, with a standee object the preview can read.
local function card_unit(id, owner, card_name, pos)
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = card_name,
        position = pos,
        guid = "standee_" .. id,
        stats = stats,
        max_health = stats.hp,
        base_radius = 0.5,
    })
    local held = { pos[1], pos[2], pos[3] }
    local obj = _tts_mock.make_object({ guid = "standee_" .. id })
    obj.type = "Generic"
    obj.getPosition = function()
        return { x = held[1], y = held[2], z = held[3] }
    end
    obj.setPositionSmooth = function() end
    obj.setPosition = function() end
    obj.hold_at = function(x, y, z)
        held = { x, y, z }
    end
    objects["standee_" .. id] = obj
    return id, obj
end

local function active_menu(card_name)
    local uid, obj = card_unit("mover", "player1", card_name or SPD8, { 0, 1, 0 })
    State.current_activation = { unit_id = uid, player_key = "player1", ap = 2 }
    State.pending_decision = { type = "action_choose_action", player_key = "player1" }
    return uid, obj
end

local function granted_ally(cap)
    card_unit("act", "player1", SPD5, { -8, 1, -8 })
    State.current_activation = { unit_id = "act", player_key = "player1", ap = 1 }
    local uid, ally = card_unit("ally", "player1", SPD8, { 0, 1, 0 })
    Phases._action_mode = "granted_move"
    State.pending_decision = {
        type = "action_granted_move",
        player_key = "player1",
        context = { unit_id = "ally", max_inches = cap },
    }
    return uid, ally
end

local function rest()
    _tts_mock.wait_time_step()
    _tts_mock.wait_time_step()
end

local function last_lines()
    return vector_calls[#vector_calls] or {}
end

local function last_hint()
    return hint_writes[#hint_writes]
end

local function is_green(c)
    return c[2] > 0.8 and c[1] < 0.5 and c[3] < 0.5
end
local function is_red(c)
    return c[1] > 0.8 and c[2] < 0.5 and c[3] < 0.5
end
---The beyond colour IS the preview's amber constant, and that constant is amber.
local function assert_amber(c, what)
    assert.are.same(Bridge.MOVE_PREVIEW_COLORS.unknown, c, what)
    assert.is_true(c[1] > 0.8 and c[2] >= 0.5 and c[2] < 0.9 and c[3] < 0.4, what)
end

describe("S191 B. the move preview past the limit", function()
    it("B1. within range: green and the old line, unchanged", function()
        local _, obj = active_menu(SPD8)
        obj.hold_at(5, 1, 0)
        onObjectPickUp("Red", obj)
        rest()
        local r = Bridge._move_preview.result
        assert.are.equal("ok", r.state)
        assert.is_falsy(r.beyond)
        assert.is_true(is_green(last_lines()[1].color))
        assert.is_true(is_green(last_lines()[2].color))
        assert.are.equal('Move 5" of 8"', last_hint())
    end)

    it(
        "B2. a basic move held 0.3 in past SPD: amber, the beyond line, path at the limit; the drop still clamps",
        function()
            local uid, obj = active_menu(SPD5)
            obj.hold_at(5.3, 1, 0)
            onObjectPickUp("Red", obj)
            rest()
            local r = Bridge._move_preview.result
            assert.are.equal("ok", r.state, "the drop is still accepted")
            assert.is_true(r.beyond)
            local lines = last_lines()
            assert_amber(lines[1].color, "the path is amber")
            assert_amber(lines[2].color, "the ring is amber")
            local poly = lines[1].points
            assert.is_near(5, poly[#poly][1], 1e-6, "the path ends at the clamped point")
            assert.are.equal('Beyond range: the move will stop at 5"', last_hint())
            -- The drop: accepted and clamped, as before.
            UI_Decision.resolve = function(payload)
                Phases._action_execute(payload)
            end
            onObjectDrop("Red", obj)
            assert.is_near(5, State.units[uid].position[1], 1e-6)
        end
    )

    it("B3. a 3 in grant held at 4 in: amber, the beyond line with the cap, path at the cap", function()
        local _, ally = granted_ally(3)
        ally.hold_at(4, 1, 0)
        onObjectPickUp("Red", ally)
        rest()
        local r = Bridge._move_preview.result
        assert.are.equal("ok", r.state)
        assert.is_true(r.beyond)
        assert.is_near(3, r.dest[1], 1e-6)
        local poly = last_lines()[1].points
        assert.is_near(3, poly[#poly][1], 1e-6)
        assert_amber(last_lines()[1].color, "the path")
        assert_amber(last_lines()[2].color, "the ring")
        assert.are.equal('Beyond range: the move will stop at 3"', last_hint())
    end)

    it("B4a. beyond range with no AP keeps the door's refusal", function()
        local _, obj = active_menu(SPD5)
        State.current_activation.ap = 0
        obj.hold_at(5.3, 1, 0)
        onObjectPickUp("Red", obj)
        rest()
        local r = Bridge._move_preview.result
        assert.are.equal("refused", r.state)
        assert.are.equal("Move failed: insufficient AP", last_hint())
    end)

    it("B4b. beyond the cap onto a clamped point that stacks keeps Blocked", function()
        local _, ally = granted_ally(3)
        card_unit("b", "player2", BLOCKER, { 3.2, 1, 0 })
        ally.hold_at(5, 1, 0)
        onObjectPickUp("Red", ally)
        rest()
        assert.are.equal("refused", Bridge._move_preview.result.state)
        assert.is_true(is_red(last_lines()[1].color))
        assert.are.equal("Blocked: would stack on another unit", last_hint())
    end)

    it("B4c. beyond the cap with a refused route keeps the route refusal", function()
        -- Cap 3; the clamped point at 3 is fine, but a blocker sits on the
        -- chord and a 3 in path cannot go round it.
        local _, ally = granted_ally(3)
        card_unit("b", "player2", BLOCKER, { 1.5, 1, 0 })
        ally.hold_at(6, 1, 0)
        onObjectPickUp("Red", ally)
        rest()
        local r = Bridge._move_preview.result
        assert.are.equal("refused", r.state)
        assert.is_nil(last_hint():find("Beyond range", 1, true), last_hint())
    end)

    it("B5. a hold within the rounding tolerance of the limit stays green", function()
        local _, obj = active_menu(SPD5)
        obj.hold_at(5.03, 1, 0)
        onObjectPickUp("Red", obj)
        rest()
        assert.is_falsy(Bridge._move_preview.result.beyond)
        assert.is_true(is_green(last_lines()[1].color))
        assert.are.equal('Move 5" of 5"', last_hint())
    end)

    it("B6. a basic move held well past the clamp window is refused: red, Too far, no beyond line", function()
        local uid, obj = active_menu(SPD5)
        obj.hold_at(7, 1, 0)
        onObjectPickUp("Red", obj)
        rest()
        local r = Bridge._move_preview.result
        assert.are.equal("refused", r.state)
        assert.is_falsy(r.beyond)
        assert.is_true(is_red(last_lines()[1].color))
        assert.is_true(is_red(last_lines()[2].color))
        assert.are.equal('Too far: 7" of 5"', last_hint())
        -- The drop: refused, not shortened (owner, 2026-12-03).
        UI_Decision.resolve = function(payload)
            Phases._action_execute(payload)
        end
        onObjectDrop("Red", obj)
        assert.is_near(0, State.units[uid].position[1], 1e-6, "the unit did not move")
    end)

    ---An 8 SPD ally on a 6 in grant, held at 7 in, a model on the chord.
    local function beyond_behind_a_model()
        local _, ally = granted_ally(6)
        card_unit("b", "player2", BLOCKER, { 3, 1, 0 })
        ally.hold_at(7, 1, 0)
        return ally
    end

    it("B7. beyond the cap, route not searched yet: the checking line and grey, no stop point", function()
        local ally = beyond_behind_a_model()
        onObjectPickUp("Red", ally) -- the pickup's cheap check never searches
        local r = Bridge._move_preview.result
        assert.are.equal("checking", r.state)
        assert.is_true(r.beyond, "PRECONDITION: held beyond the cap")
        assert.are.equal("Checking route...", last_hint())
        assert.are.same(Bridge.MOVE_PREVIEW_COLORS.checking, last_lines()[1].color)
        assert.are.same(Bridge.MOVE_PREVIEW_COLORS.checking, last_lines()[2].color)
    end)

    it("B8. beyond the cap, the preview's search gave up: the long-detour line, no stop point", function()
        local cap = Movement.PREVIEW_NODE_CAP
        Movement.PREVIEW_NODE_CAP = 1
        local ally = beyond_behind_a_model()
        onObjectPickUp("Red", ally)
        rest()
        local r = Bridge._move_preview.result
        Movement.PREVIEW_NODE_CAP = cap
        assert.are.equal("unknown", r.state)
        assert.is_true(r.beyond, "PRECONDITION: held beyond the cap")
        assert.are.equal("Long detour: drop to check", last_hint())
        assert.are.same(Bridge.MOVE_PREVIEW_COLORS.unknown, last_lines()[1].color)
    end)
end)
