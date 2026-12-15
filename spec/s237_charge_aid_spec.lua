-- S237: the charge aid (owner, 2026-12-13: "I like some more visual information
-- for LoS or charge availability so that players understand who they can charge
-- and why. Dont want to overload UI though.").
--
--   A. Movement.charge_targets: every enemy within charge range, "ok" (a landing
--      the charge door accepts exists) or "blocked" (with a readable reason);
--      enemies out of range are not listed. Pure: no engagement write, no event,
--      no line.
--   R. The rings: while the human's active unit is in Charge mode, a green ring
--      round each enemy it can charge and a red ring round each enemy in range it
--      cannot. Never for a bot seat; gone when the mode, the activation or the
--      charge ends; computed once per board, not per render.
--   C. The live lane: while the charger is held in Charge mode, the swept lane
--      (two lines a base radius either side) and a ring at the landing, green
--      exactly when the drop is accepted and red exactly when it is refused, on
--      four geometries (clear; a unit in the lane; terrain in the lane; no enemy
--      in reach). A red lane says why on the hint line; a blocking unit or husk
--      is outlined.
--   D. The refusal chat line names a blocking unit by its card name.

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

local CHARGER = "Knight of Astaris" -- SPD 5: a 10" charge, 1" reach
local FOE = "Warden's Lancer"
local SCREEN = "Armored Revenant"

local said, vector_calls, hint_writes, objects, runs
local orig_radius, orig_charge_run, orig_is_bot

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
    Phases._charge_skill_armed = nil
    Phases._move_continuation = nil
    Phases._pending_position_skill = nil
    Phases._pending_position_spell = nil
    Phases.reset_reprompt_bounds()
    Bridge._base_radius_cache = {}
    Bridge._movement_range = nil
    Bridge._charge_aid = nil
    Bridge.move_preview_stop()
    State.current_phase = "action"
    State.active_player = "player1"
end

before_each(function()
    _tts_mock.snapshot()
    orig_radius = Bridge.get_base_radius
    orig_charge_run = Phases._charge_run
    orig_is_bot = State.is_bot
    Bridge.get_base_radius = function()
        return 0.5
    end
    reset_all()
    said, vector_calls, hint_writes, objects, runs = {}, {}, {}, {}, {}
    -- The charge's run (the move and the attack) is not under test: the door
    -- accepting the drop is. Recorded, so a spec reads "the door let it through".
    Phases._charge_run = function(uid, target_id, dest)
        runs[#runs + 1] = { uid = uid, target_id = target_id, dest = dest }
    end
    _G.printToAll = function(msg)
        table.insert(said, tostring(msg))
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
    Bridge.get_base_radius = orig_radius
    Phases._charge_run = orig_charge_run
    State.is_bot = orig_is_bot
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
    obj.getGUID = function()
        return "standee_" .. id
    end
    obj.setPositionSmooth = function() end
    obj.setPosition = function() end
    obj.hold_at = function(x, y, z)
        held = { x, y, z }
    end
    objects["standee_" .. id] = obj
    return id, obj
end

---The charger "A" (player 1, Red) at its action menu, in Charge mode.
local function charge_menu()
    local uid, obj = card_unit("A", "player1", CHARGER, { 0, 1, 0 })
    State.current_activation = { unit_id = uid, player_key = "player1", ap = 2 }
    State.pending_decision = { type = "action_choose_action", player_key = "player1", context = {} }
    Phases._action_mode = "charge"
    return uid, obj
end

---A tall or short square region centred at (cx, cz).
local function square_terrain(card_name, cx, cz, half, kind)
    local poly =
        { { cx - half, cz - half }, { cx + half, cz - half }, { cx + half, cz + half }, { cx - half, cz + half } }
    Terrain.register_terrain({
        guid = "t_" .. card_name,
        card_name = card_name,
        position = { cx, 0, cz },
        footprint = Geometry.make_footprint({ poly }, { cx, 0 }, 0),
        regions = { { kind = kind, polygon = poly } },
        skills = {},
    })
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

---The closed circles (49-point polylines) in a line set, with their centres.
local function circles(lines)
    local out = {}
    for _, ln in ipairs(lines) do
        local pts = ln.points
        if type(pts) == "table" and #pts == 49 then
            local sx, sz = 0, 0
            for i = 1, 48 do
                sx, sz = sx + pts[i][1], sz + pts[i][3]
            end
            local cx, cz = sx / 48, sz / 48
            local dx, dz = pts[1][1] - cx, pts[1][3] - cz
            out[#out + 1] = { x = cx, z = cz, r = math.sqrt(dx * dx + dz * dz), color = ln.color, line = ln }
        end
    end
    return out
end

---The coloured ring round (x, z), or nil. `pred` picks the colour.
local function ring_at(lines, x, z, pred)
    for _, c in ipairs(circles(lines)) do
        if math.abs(c.x - x) < 1e-3 and math.abs(c.z - z) < 1e-3 and pred(c.color) then
            return c
        end
    end
    return nil
end

local function any_ring_at(lines, x, z)
    return ring_at(lines, x, z, function(c)
        return is_green(c) or is_red(c)
    end)
end

local function by_target(list)
    local out = {}
    for _, e in ipairs(list) do
        out[e.target_id] = e
    end
    return out
end

-- ======================================================================
describe("S237 A. Movement.charge_targets", function()
    it("A1. an enemy in range with a clear lane is ok; one out of range and an ally are not listed", function()
        charge_menu()
        card_unit("T", "player2", FOE, { 7, 1, 0 })
        card_unit("far", "player2", FOE, { 0, 1, 20 })
        card_unit("pal", "player1", FOE, { 0, 1, 3 })
        local got = by_target(Movement.charge_targets("A"))
        assert.are.equal("ok", got.T and got.T.status)
        assert.is_nil(got.far, "out of charge range: no entry")
        assert.is_nil(got.pal, "an ally is never listed")
        assert.is_table(got.T.landing, "the landing the door accepts")
    end)

    it("A2. a unit in the lane: blocked, and the reason names it by its card name, not its id", function()
        charge_menu()
        card_unit("T", "player2", FOE, { 7, 1, 0 })
        card_unit("B", "player2", SCREEN, { 2.5, 1, 0.6 })
        -- S246: a charge may sidestep inside its traced line; an ally clear of
        -- the straight lane closes the gap below B (0.8" between rims, the base is 1")
        card_unit("B2", "player1", SCREEN, { 2.5, 1, -1.3 })
        local got = by_target(Movement.charge_targets("A"))
        local t = got.T
        assert.are.equal("blocked", t and t.status)
        assert.truthy(t.reason:find("blocked by " .. SCREEN, 1, true), t.reason)
        assert.is_nil(t.reason:find("blocked by B)", 1, true), t.reason)
        assert.are.equal(SCREEN, t.blocker_name)
    end)

    it("A3. a tall wall screening line of sight: blocked, the wall named", function()
        charge_menu()
        card_unit("T", "player2", FOE, { 5, 1, 0 })
        square_terrain("Fleshgarden", 2.5, 0, 2, "tall")
        local got = by_target(Movement.charge_targets("A"))
        assert.are.equal("blocked", got.T and got.T.status)
        assert.are.equal("no line of sight (Fleshgarden in the way)", got.T.reason)
        assert.are.equal("Fleshgarden", got.T.blocker_name)
    end)

    it("A4. pure: the engaged pairs, the events and the chat are untouched", function()
        charge_menu()
        card_unit("T", "player2", FOE, { 7, 1, 0 })
        card_unit("B", "player2", SCREEN, { 2.5, 1, 0.6 })
        -- S246: a charge may sidestep inside its traced line; an ally clear of
        -- the straight lane closes the gap below B (0.8" between rims, the base is 1")
        card_unit("B2", "player1", SCREEN, { 2.5, 1, -1.3 })
        local pairs_before = Engagement._engaged_pairs
        local fired = {}
        local orig_fire = Events.fire
        Events.fire = function(name, ...)
            fired[#fired + 1] = name
            return orig_fire(name, ...)
        end
        Movement.charge_targets("A")
        Events.fire = orig_fire
        assert.are.equal(pairs_before, Engagement._engaged_pairs, "the pairs table is the same table")
        assert.are.same({}, fired)
        assert.are.same({}, said)
        assert.is_nil(Movement._query_memo, "the memo it opened is closed")
    end)

    it("A5. cost: three clear enemies take at most 3 landing checks each", function()
        charge_menu()
        card_unit("T1", "player2", FOE, { 7, 1, 0 })
        card_unit("T2", "player2", FOE, { 0, 1, 7 })
        card_unit("T3", "player2", FOE, { -7, 1, 0 })
        local n = 0
        local orig = Movement.validate_charge_destination
        Movement.validate_charge_destination = function(...)
            n = n + 1
            return orig(...)
        end
        local list = Movement.charge_targets("A")
        Movement.validate_charge_destination = orig
        assert.are.equal(3, #list)
        assert.is_true(n <= 9, "landing checks: " .. n)
    end)
end)

-- ======================================================================
describe("S237 R. the rings round the enemies", function()
    local function board()
        charge_menu()
        card_unit("T", "player2", FOE, { 7, 1, 0 })
        card_unit("B", "player2", SCREEN, { 2.5, 1, 0.6 })
        -- S246: a charge may sidestep inside its traced line; an ally clear of
        -- the straight lane closes the gap below B (0.8" between rims, the base is 1")
        card_unit("B2", "player1", SCREEN, { 2.5, 1, -1.3 })
        card_unit("far", "player2", FOE, { 0, 1, 20 })
    end

    it("R1. Charge mode on: green round a chargeable enemy, red round a blocked one, none out of range", function()
        board()
        Bridge.show_movement_range("A")
        local lines = last_lines()
        assert.truthy(ring_at(lines, 7, 0, is_red), "T is in range but the lane is blocked")
        assert.truthy(ring_at(lines, 2.5, 0.6, is_green), "B can be charged")
        assert.is_nil(any_ring_at(lines, 0, 20), "out of range: no ring")
        local ring = ring_at(lines, 2.5, 0.6, is_green)
        assert.is_true(ring.r > Movement.to_tts(0.5), "the ring sits outside the base")
        assert.are.equal(Bridge.CHARGE_AID_THICKNESS, ring.line.thickness)
    end)

    it("R2. a bot's active unit gets no rings, and no classification runs", function()
        board()
        State.is_bot = function(pk)
            return pk == "player1"
        end
        local n = 0
        local orig = Movement.charge_targets
        Movement.charge_targets = function(...)
            n = n + 1
            return orig(...)
        end
        Bridge.show_movement_range("A")
        Movement.charge_targets = orig
        assert.is_nil(any_ring_at(last_lines(), 2.5, 0.6))
        assert.are.equal(0, n)
    end)

    it("R3. no rings outside Charge mode; leaving it (the toggle) or the activation's end clears them", function()
        board()
        Phases._action_mode = nil
        Bridge.show_movement_range("A")
        assert.is_nil(any_ring_at(last_lines(), 2.5, 0.6), "plain move: no rings")
        Phases._action_mode = "charge"
        Bridge._render_overlays()
        assert.truthy(any_ring_at(last_lines(), 2.5, 0.6))
        onToggleChargeMode({ color = "Red" })
        assert.is_nil(Phases._action_mode, "PRECONDITION: the toggle left Charge mode")
        assert.is_nil(any_ring_at(last_lines(), 2.5, 0.6), "the toggle cleared them")
        onToggleChargeMode({ color = "Red" })
        assert.truthy(any_ring_at(last_lines(), 2.5, 0.6), "the toggle drew them")
        Bridge.hide_movement_range()
        assert.is_nil(any_ring_at(last_lines(), 2.5, 0.6), "the activation's teardown cleared them")
    end)

    it("R4. one classification per board: renders reuse it, a moved model recomputes", function()
        board()
        local n = 0
        local orig = Movement.charge_targets
        Movement.charge_targets = function(...)
            n = n + 1
            return orig(...)
        end
        Bridge.show_movement_range("A")
        Bridge._render_overlays()
        Bridge._render_overlays()
        assert.are.equal(1, n, "three renders, one classification")
        State.units.B.position = { 2.5, 1, 3 }
        Bridge._render_overlays()
        Movement.charge_targets = orig
        assert.are.equal(2, n, "a moved model recomputes")
        assert.truthy(ring_at(last_lines(), 7, 0, is_green), "B moved out of the lane: T is green now")
    end)

    it("R5. the committed charge clears them; a refused drop keeps them", function()
        board()
        Bridge.show_movement_range("A")
        local obj = objects.standee_A
        UI_Decision.resolve = function(payload)
            Phases._action_execute(payload)
        end
        -- Refused: no enemy in reach of this drop.
        obj.hold_at(0, 1, -4)
        onObjectDrop("Red", obj)
        assert.are.equal(0, #runs, "PRECONDITION: refused")
        assert.are.equal("charge", Phases._action_mode)
        assert.truthy(any_ring_at(last_lines(), 2.5, 0.6), "still in Charge mode: rings stay")
        -- Accepted: B, straight in.
        obj.hold_at(1.3, 1, 0.3)
        onObjectDrop("Red", obj)
        assert.are.equal(1, #runs, "PRECONDITION: the door accepted the drop")
        assert.is_nil(any_ring_at(last_lines(), 2.5, 0.6), "the charge is under way: rings gone")
        assert.is_nil(any_ring_at(last_lines(), 7, 0))
    end)

    it("R6. after a reload (no activation, a stale mode) a render neither throws nor rings", function()
        board()
        State.current_activation = nil
        Bridge._movement_range = { unit_id = "A" }
        assert.has_no.errors(function()
            Bridge._render_overlays()
        end)
        assert.is_nil(any_ring_at(last_lines(), 2.5, 0.6))
        Bridge._movement_range = nil
        State.units = {}
        assert.has_no.errors(function()
            Bridge._render_overlays()
        end)
    end)
end)

-- ======================================================================
describe("S237 C. the live charge lane", function()
    UI_Decision = UI_Decision or {}

    local function drop(obj)
        UI_Decision.resolve = function(payload)
            Phases._action_execute(payload)
        end
        onObjectDrop("Red", obj)
    end

    ---The two lane lines (2-point polylines) of the last line set.
    local function lane_lines()
        local out = {}
        for _, ln in ipairs(last_lines()) do
            if type(ln.points) == "table" and #ln.points == 2 then
                out[#out + 1] = ln
            end
        end
        return out
    end

    it("C0. Charge mode starts the preview for the active unit (kind charge), Shift still does not", function()
        local _, obj = charge_menu()
        onObjectPickUp("Red", obj)
        assert.is_true(Bridge.move_preview_active())
        assert.are.equal("charge", Bridge._move_preview.kind)
        Bridge.move_preview_stop()
        Phases._action_mode = "shift"
        onObjectPickUp("Red", obj)
        assert.is_false(Bridge.move_preview_active())
    end)

    it("C1. a clear lane into reach: green lane, green landing ring, no hint text; the drop is accepted", function()
        local uid, obj = charge_menu()
        card_unit("T", "player2", FOE, { 7, 1, 0 })
        obj.hold_at(5.9, 1, 0)
        onObjectPickUp("Red", obj)
        rest()
        local r = Bridge._move_preview.result
        assert.are.equal("ok", r.state, tostring(r.reason))
        local lanes = lane_lines()
        assert.are.equal(2, #lanes, "two lane lines")
        assert.is_true(is_green(lanes[1].color) and is_green(lanes[2].color))
        -- The lane lines sit a base radius (0.5") either side of the centre line.
        local zs = { lanes[1].points[1][3], lanes[2].points[1][3] }
        table.sort(zs)
        assert.is_near(-Movement.to_tts(0.5), zs[1], 1e-6)
        assert.is_near(Movement.to_tts(0.5), zs[2], 1e-6)
        assert.truthy(ring_at(last_lines(), r.dest[1], r.dest[3], is_green), "the landing ring")
        assert.is_nil(Bridge.move_preview_hint(), "green says nothing extra")
        assert.are.equal(UI_Engine.hint_text(), last_hint())
        drop(obj)
        assert.are.equal(1, #runs, "green: the door accepted the drop")
        assert.are.equal("T", runs[1].target_id)
        assert.are.equal(0, State.current_activation.ap)
        assert.are.equal(uid, runs[1].uid)
    end)

    it("C2. a unit in the lane: red, the blocker outlined, the hint names it; the drop is refused", function()
        local _, obj = charge_menu()
        card_unit("T", "player2", FOE, { 7, 1, 0 })
        card_unit("B", "player2", SCREEN, { 2.5, 1, 0.6 })
        -- S246: a charge may sidestep inside its traced line; an ally clear of
        -- the straight lane closes the gap below B (0.8" between rims, the base is 1")
        card_unit("B2", "player1", SCREEN, { 2.5, 1, -1.3 })
        obj.hold_at(5.9, 1, 0)
        onObjectPickUp("Red", obj)
        rest()
        local r = Bridge._move_preview.result
        assert.are.equal("refused", r.state)
        local lanes = lane_lines()
        assert.are.equal(2, #lanes)
        assert.is_true(is_red(lanes[1].color) and is_red(lanes[2].color))
        assert.truthy(ring_at(last_lines(), 2.5, 0.6, is_red), "the blocking unit is outlined")
        assert.are.equal("Path blocked by " .. SCREEN, last_hint())
        drop(obj)
        assert.are.equal(0, #runs, "red: the door refused the drop")
        assert.are.equal(2, State.current_activation.ap, "nothing spent")
        local line = table.concat(said, "\n")
        -- D: the chat line names the blocking unit by its card name.
        assert.truthy(
            line:find(
                "Invalid charge: could not draw straight line to the point you chose (blocked by " .. SCREEN .. ")",
                1,
                true
            ),
            line
        )
    end)

    it("C3. terrain in the lane: red lane, no unit outline, the hint names the piece; the drop is refused", function()
        local _, obj = charge_menu()
        card_unit("T", "player2", FOE, { 7, 1, 0 })
        square_terrain("Low Wall", 3, 0, 0.3, "short")
        obj.hold_at(5.9, 1, 0)
        onObjectPickUp("Red", obj)
        rest()
        local r = Bridge._move_preview.result
        assert.are.equal("refused", r.state)
        local lanes = lane_lines()
        assert.is_true(is_red(lanes[1].color) and is_red(lanes[2].color))
        assert.are.equal(1, #circles(last_lines()), "only the landing ring: terrain is not outlined")
        assert.are.equal("Path blocked by Low Wall", last_hint())
        drop(obj)
        assert.are.equal(0, #runs, "red: the door refused the drop")
    end)

    it("C4. a landing with no enemy in reach: red, the hint says so; the drop is refused", function()
        local _, obj = charge_menu()
        card_unit("T", "player2", FOE, { 7, 1, 0 })
        obj.hold_at(3, 1, -3)
        onObjectPickUp("Red", obj)
        rest()
        assert.are.equal("refused", Bridge._move_preview.result.state)
        assert.is_true(is_red(lane_lines()[1].color))
        assert.are.equal("No enemy in reach at this landing", last_hint())
        drop(obj)
        assert.are.equal(0, #runs)
        assert.truthy(table.concat(said, "\n"):find("Invalid charge: must land adjacent to an enemy", 1, true))
    end)

    it("C5. too far: red, and the drop is refused", function()
        local _, obj = charge_menu()
        card_unit("T", "player2", FOE, { 14, 1, 0 })
        obj.hold_at(12.9, 1, 0)
        onObjectPickUp("Red", obj)
        rest()
        assert.are.equal("refused", Bridge._move_preview.result.state)
        assert.truthy(last_hint():find("Too far", 1, true), last_hint())
        drop(obj)
        assert.are.equal(0, #runs)
    end)

    it("C6. the preview is pure: no chat line, no AP, the pairs untouched, no event", function()
        local _, obj = charge_menu()
        card_unit("T", "player2", FOE, { 7, 1, 0 })
        card_unit("B", "player2", SCREEN, { 2.5, 1, 0.6 })
        -- S246: a charge may sidestep inside its traced line; an ally clear of
        -- the straight lane closes the gap below B (0.8" between rims, the base is 1")
        card_unit("B2", "player1", SCREEN, { 2.5, 1, -1.3 })
        local pairs_before = Engagement._engaged_pairs
        local fired = 0
        local orig_fire = Events.fire
        Events.fire = function(...)
            fired = fired + 1
            return orig_fire(...)
        end
        obj.hold_at(5.9, 1, 0)
        onObjectPickUp("Red", obj)
        rest()
        obj.hold_at(2.0, 1, -0.5)
        rest()
        Events.fire = orig_fire
        assert.are.same({}, said)
        assert.are.equal(2, State.current_activation.ap)
        assert.are.equal(pairs_before, Engagement._engaged_pairs)
        assert.are.equal(0, fired)
    end)

    it("C7. green == accepted and red == refused across a sweep of held points", function()
        card_unit("T", "player2", FOE, { 7, 1, 0 })
        card_unit("B", "player2", SCREEN, { 2.5, 1, 1.4 })
        square_terrain("Low Wall", 3.5, -1.6, 0.3, "short")
        local points = {
            { 5.9, 0 },
            { 5.5, 0.4 },
            { 5.8, -0.5 },
            { 6.0, 1.0 },
            { 3.0, -3.0 },
            { 1.4, 1.3 },
            { 5.0, -1.6 },
            { 4.0, 0 },
        }
        local seen = { ok = 0, refused = 0 }
        for _, pt in ipairs(points) do
            reset_all()
            runs = {}
            card_unit("T", "player2", FOE, { 7, 1, 0 })
            card_unit("B", "player2", SCREEN, { 2.5, 1, 1.4 })
            square_terrain("Low Wall", 3.5, -1.6, 0.3, "short")
            local _, obj = charge_menu()
            obj.hold_at(pt[1], 1, pt[2])
            local r = Bridge.charge_preview_compute("A", { pt[1], 1, pt[2] })
            drop(obj)
            local accepted = #runs == 1
                or (State.pending_decision and State.pending_decision.type == "action_charge_pick_target")
            assert.are.equal(
                r.state == "ok",
                accepted,
                string.format("(%.1f, %.1f): %s", pt[1], pt[2], tostring(r.reason))
            )
            seen[r.state] = seen[r.state] + 1
        end
        assert.is_true(seen.ok >= 2 and seen.refused >= 3, "the sweep covers both: " .. seen.ok .. "/" .. seen.refused)
    end)
end)
