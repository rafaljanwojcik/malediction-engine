-- S238 (S237 round 2): the charge aid's review fixes and click-to-charge.
--
--   F. Review fixes: the rings and the lane use the charge door's own gate
--      (Single Minded, an armed Rushdown that cannot be used, AP); Frenzied does
--      not block a charge; the pick offers only targets whose landing the door
--      accepts (one -> charged at once, none -> refused); the 2xSPD overshoot
--      clamp; the reactive charge's readable blocker; a husk's outline radius.
--   C. Click-to-charge (owner, 2026-12-13): a "Charge" button on every ringed
--      enemy; a green click charges through the drag's own door with the
--      engine's landing and the standee glides there; a red click changes
--      nothing, draws the red lane and says why; buttons go where rings go;
--      none for a bot seat; a bot / agent answer's target_id is still ignored.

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

local said, vector_calls, objects, runs, buttons
local orig_radius, orig_charge_run, orig_is_bot, orig_resolve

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
    Bridge._charge_flash = nil
    Bridge._unit_buttons = {}
    Bridge.move_preview_stop()
    State.current_phase = "action"
    State.active_player = "player1"
end

before_each(function()
    _tts_mock.snapshot()
    orig_radius = Bridge.get_base_radius
    orig_charge_run = Phases._charge_run
    orig_is_bot = State.is_bot
    orig_resolve = UI_Decision.resolve
    Bridge.get_base_radius = function()
        return 0.5
    end
    reset_all()
    said, vector_calls, objects, runs, buttons = {}, {}, {}, {}, {}
    Phases._charge_run = function(uid, target_id, dest)
        runs[#runs + 1] = { uid = uid, target_id = target_id, dest = dest }
    end
    UI_Decision.resolve = function(payload)
        Phases._action_execute(payload)
    end
    _G.printToAll = function(msg)
        table.insert(said, tostring(msg))
    end
    _G.Global.setVectorLines = function(lines)
        table.insert(vector_calls, lines)
    end
    _G.UI.setAttribute = function() end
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
    UI_Decision.resolve = orig_resolve
    Combat._die_override = nil
    Combat._die_override_persist = false
    _tts_mock.wait_reset()
    _tts_mock.restore()
end)

---A unit built from its CARD_DB row, with a standee that records its buttons.
local function card_unit(id, owner, card_name, pos, with_skills)
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = nil
    if with_skills then
        skills = {}
        for _, sk in ipairs(card.skills or {}) do
            skills[#skills + 1] = { name = sk.name, level = sk.level }
        end
    end
    State.add_test_unit({
        skills = skills,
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
    obj.setPositionSmooth = function(p)
        held = { p.x or p[1], p.y or p[2], p.z or p[3] }
    end
    obj.setPosition = function(p)
        held = { p.x or p[1], p.y or p[2], p.z or p[3] }
    end
    obj.setLock = function() end
    obj.createButton = function(b)
        buttons[#buttons + 1] =
            { guid = "standee_" .. id, label = b.label, tooltip = b.tooltip, color = b.color, scale = b.scale }
    end
    obj.clearButtons = function()
        for i = #buttons, 1, -1 do
            if buttons[i].guid == "standee_" .. id then
                table.remove(buttons, i)
            end
        end
    end
    obj.hold_at = function(x, y, z)
        held = { x, y, z }
    end
    objects["standee_" .. id] = obj
    if with_skills then
        EffectRegistry.register_unit_skills(id)
    end
    return id, obj
end

---The charger "A" (player 1, Red) at its action menu, in Charge mode, its
---range circle up (as the activation's start draws it).
local function charge_menu(ap)
    local uid, obj = card_unit("A", "player1", CHARGER, { 0, 1, 0 })
    State.current_activation = { unit_id = uid, player_key = "player1", ap = ap or 2 }
    State.pending_decision = { type = "action_choose_action", player_key = "player1", context = {} }
    Phases._action_mode = "charge"
    Bridge._movement_range = { unit_id = uid }
    return uid, obj
end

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
    return poly
end

local function last_lines()
    return vector_calls[#vector_calls] or {}
end

local function is_green(c)
    return c[2] > 0.8 and c[1] < 0.5 and c[3] < 0.5
end
local function is_red(c)
    return c[1] > 0.8 and c[2] < 0.5 and c[3] < 0.5
end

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

local function ring_at(lines, x, z, pred)
    for _, c in ipairs(circles(lines)) do
        if math.abs(c.x - x) < 1e-3 and math.abs(c.z - z) < 1e-3 and pred(c.color) then
            return c
        end
    end
    return nil
end

local function lanes(lines)
    local out = {}
    for _, ln in ipairs(lines) do
        if type(ln.points) == "table" and #ln.points == 2 then
            out[#out + 1] = ln
        end
    end
    return out
end

local function by_target(list)
    local out = {}
    for _, e in ipairs(list) do
        out[e.target_id] = e
    end
    return out
end

local function chat()
    return table.concat(said, "\n")
end

local function charge_buttons()
    local out = {}
    for _, e in ipairs(Bridge._unit_buttons) do
        if e.btn_type == "charge" then
            out[e.unit_id] = true
        end
    end
    return out
end

---Round 4 (P4): a green Charge button arms on the first click and charges on
---the second (its "Confirm").
local function confirm_click(obj)
    onUnitTargetClick(obj, "Red")
    onUnitTargetClick(obj, "Red")
end

---Let every parked pause elapse (the glide's ticks and the lane's timer).
local function flush()
    for _ = 1, 5000 do
        if _tts_mock.wait_time_step() == 0 then
            return
        end
    end
end

local function drop(obj, x, z)
    obj.hold_at(x, 1, z)
    onObjectDrop("Red", obj)
end

-- ======================================================================
describe("S238 F. review fixes", function()
    it("F2. Single Minded: every ring red with the door's line, the lane red, the drop refused", function()
        local _, obj = charge_menu()
        State.current_activation.single_minded = true
        card_unit("T", "player2", FOE, { 7, 1, 0 })
        local got = by_target(Movement.charge_targets("A"))
        assert.are.equal("blocked", got.T.status)
        assert.are.equal("Single Minded: may only move or attack", got.T.reason)
        Bridge._render_overlays()
        assert.truthy(ring_at(last_lines(), 7, 0, is_red))
        local r = Bridge.charge_preview_compute("A", { 5.9, 1, 0 })
        assert.are.equal("refused", r.state)
        assert.are.equal("Single Minded: may only move or attack", r.text)
        drop(obj, 5.9, 0)
        assert.are.equal(0, #runs)
    end)

    it("F2b. the rings follow the gate on the SAME board (the cache is keyed on it)", function()
        charge_menu()
        card_unit("T", "player2", FOE, { 7, 1, 0 })
        Bridge._render_overlays()
        assert.truthy(ring_at(last_lines(), 7, 0, is_green), "PRECONDITION: green")
        State.current_activation.single_minded = true
        Bridge._render_overlays()
        assert.truthy(ring_at(last_lines(), 7, 0, is_red), "the gate turned it red, no board change")
    end)

    it("F4a. Frenzied does not stop a charge: green lane and rings, the drop accepted", function()
        local _, obj = charge_menu()
        State.current_activation.frenzied_must_charge = true
        card_unit("T", "player2", FOE, { 7, 1, 0 })
        assert.are.equal("ok", by_target(Movement.charge_targets("A")).T.status)
        assert.are.equal("ok", Bridge.charge_preview_compute("A", { 5.9, 1, 0 }).state)
        drop(obj, 5.9, 0)
        assert.are.equal(1, #runs)
    end)

    it("F4b. an armed Rushdown the unit cannot use: red with the skill's line; the drop refused", function()
        local _, obj = charge_menu()
        Phases._charge_skill_armed = { unit_id = "A", skill_name = "Rushdown" }
        card_unit("T", "player2", FOE, { 7, 1, 0 })
        local r = Bridge.charge_preview_compute("A", { 5.9, 1, 0 })
        assert.are.equal("refused", r.state)
        assert.truthy(r.text:find("^Rushdown: "), r.text)
        assert.are.equal(r.text, by_target(Movement.charge_targets("A")).T.reason)
        drop(obj, 5.9, 0)
        assert.are.equal(0, #runs)
        assert.truthy(chat():find(r.text, 1, true), chat())
    end)

    it("F4c. one AP: red 'Not enough AP'; the drop refused with the door's line", function()
        local _, obj = charge_menu(1)
        card_unit("T", "player2", FOE, { 7, 1, 0 })
        local r = Bridge.charge_preview_compute("A", { 5.9, 1, 0 })
        assert.are.equal("refused", r.state)
        assert.are.equal("Not enough AP", r.text)
        assert.are.equal("blocked", by_target(Movement.charge_targets("A")).T.status)
        drop(obj, 5.9, 0)
        assert.are.equal(0, #runs)
        assert.truthy(chat():find("Charge failed: insufficient AP", 1, true), chat())
    end)

    describe("F3. several enemies in reach of the landing", function()
        it("two valid: green, and the pick offers both", function()
            local _, obj = charge_menu()
            card_unit("T1", "player2", FOE, { 7, 1, 0.5 })
            card_unit("T2", "player2", FOE, { 7, 1, -0.5 })
            local r = Bridge.charge_preview_compute("A", { 5.9, 1, 0 })
            assert.are.equal("ok", r.state, tostring(r.text))
            drop(obj, 5.9, 0)
            local d = State.pending_decision
            assert.are.equal("action_charge_pick_target", d and d.type)
            assert.are.same({ "T1", "T2" }, d.context.candidates)
        end)

        it("one valid (the other off the traced line): green, charged at once with no pick", function()
            local _, obj = charge_menu()
            card_unit("T1", "player2", FOE, { 7, 1, 0 })
            card_unit("T2", "player2", FOE, { 6.2, 1, 1.4 })
            local r = Bridge.charge_preview_compute("A", { 5.9, 1, 0 })
            assert.are.equal("ok", r.state)
            drop(obj, 5.9, 0)
            assert.are.equal(1, #runs, "charged without a pick (a behaviour change: T2 used to be offered)")
            assert.are.equal("T1", runs[1].target_id)
        end)

        it("none valid: red, no pick, the drop refused", function()
            local _, obj = charge_menu()
            -- S248 (owner call 2026-12-15, the rulebook's test: the BASE stays on
            -- a traced line, Movement.charge_base_on_traced_line): at (7, +-0.8)
            -- the landing's 0.5" base is 0.25" from the clear tangent line to
            -- each -- both valid now (pinned below). The two move to (6.6,
            -- +-1.3), rim 0.48" from the landing (in reach), the base 0.71" off
            -- every line to either: true flanks.
            card_unit("T1", "player2", FOE, { 6.6, 1, 1.3 })
            card_unit("T2", "player2", FOE, { 6.6, 1, -1.3 })
            local r = Bridge.charge_preview_compute("A", { 5.9, 1, 0 })
            assert.are.equal("refused", r.state)
            -- S248: the old placement is green now
            State.units.T1.position = { 7, 1, 0.8 }
            State.units.T2.position = { 7, 1, -0.8 }
            Engagement.update()
            assert.are.equal("ok", Bridge.charge_preview_compute("A", { 5.9, 1, 0 }).state)
            State.units.T1.position = { 6.6, 1, 1.3 }
            State.units.T2.position = { 6.6, 1, -1.3 }
            Engagement.update()
            drop(obj, 5.9, 0)
            assert.are.equal(0, #runs)
            assert.are_not.equal("action_charge_pick_target", State.pending_decision and State.pending_decision.type)
            assert.truthy(chat():find("Invalid charge: ", 1, true))
        end)
    end)

    it("F4d. a small overshoot is clamped onto 2xSPD: green at the limit; the drop clamps and charges", function()
        local _, obj = charge_menu()
        card_unit("T", "player2", FOE, { 11.3, 1, 0 })
        local r = Bridge.charge_preview_compute("A", { 10.3, 1, 0 })
        assert.are.equal("ok", r.state, tostring(r.text))
        assert.is_near(10, r.dest[1], 1e-6)
        drop(obj, 10.3, 0)
        assert.are.equal(1, #runs)
        assert.is_near(10, runs[1].dest[1], 1e-6)
        assert.truthy(chat():find("Charge clamped to 2xSPD limit", 1, true))
    end)

    it("F4e. the reactive charge's refusal line names a blocking unit by its card name", function()
        card_unit("A", "player1", CHARGER, { 0, 1, 0 })
        card_unit("T", "player2", FOE, { 7, 1, 0 })
        card_unit("B", "player2", SCREEN, { 2.5, 1, 0.6 })
        -- S246: a charge may sidestep inside its traced line; an ally clear of
        -- the straight lane closes the gap below B (0.8" between rims, the base is 1")
        card_unit("B2", "player1", SCREEN, { 2.5, 1, -1.3 })
        local got
        Phases.reactive_charge("A", "T", function(res)
            got = res
        end, { label = "Sentinel" })
        assert.is_false(got and got.valid)
        assert.truthy(chat():find("blocked by " .. SCREEN, 1, true), chat())
        assert.is_nil(chat():find("blocked by B)", 1, true), chat())
        assert.truthy(tostring(got.reason):find("blocked by B)", 1, true), "the result keeps the raw reason")
    end)

    it("F4f. a husk in the lane: outlined at its own radius (a standee-less husk: 0.4 in)", function()
        charge_menu()
        card_unit("T", "player2", FOE, { 7, 1, 0 })
        -- S246: a charge may sidestep inside its traced line; h2, clear of the
        -- straight lane, closes the gap below h1
        State.husks = {
            h1 = { position = { 2.5, 1, 0.3 }, active = true },
            h2 = { position = { 2.5, 1, -1.3 }, active = true },
        }
        local r = Bridge.charge_preview_compute("A", { 5.9, 1, 0 })
        assert.are.equal("refused", r.state, tostring(r.text))
        assert.are.equal("Path blocked by a husk", r.text)
        Bridge._move_preview = { uid = "A", result = r }
        local lines = Bridge._move_preview_lines()
        Bridge._move_preview = nil
        local ring = ring_at(lines, 2.5, 0.3, is_red)
        assert.truthy(ring, "the husk is outlined")
        assert.is_near(Movement.to_tts(Placement.HUSK_BASE_RADIUS + Bridge.CHARGE_AID_RING_GAP), ring.r, 1e-6)
    end)
end)

-- ======================================================================
describe("S238 C. click-to-charge", function()
    local function board()
        local uid, obj = charge_menu()
        card_unit("T", "player2", FOE, { 7, 1, 0 })
        card_unit("B", "player2", SCREEN, { 2.5, 1, 0.6 })
        -- S246: a charge may sidestep inside its traced line; an ally clear of
        -- the straight lane closes the gap below B (0.8" between rims, the base is 1")
        card_unit("B2", "player1", SCREEN, { 2.5, 1, -1.3 })
        card_unit("far", "player2", FOE, { 0, 1, 20 })
        return uid, obj
    end

    it("C1. the Charge buttons are exactly the ringed enemies, labelled Charge, no attack Target", function()
        board()
        Phases.paint_action_targets("A")
        local ringed = {}
        for _, e in ipairs(Bridge._charge_aid_entries("A")) do
            ringed[e.target_id] = true
        end
        assert.are.same(ringed, charge_buttons())
        assert.are.same({ T = true, B = true }, ringed)
        for _, b in ipairs(buttons) do
            assert.are.equal("Charge", b.label)
        end
        for _, e in ipairs(Bridge._unit_buttons) do
            assert.are.equal("charge", e.btn_type)
        end
        local tips = {}
        for _, b in ipairs(buttons) do
            tips[b.guid] = b.tooltip
        end
        assert.are.equal("Charge " .. SCREEN, tips.standee_B)
        assert.truthy(tips.standee_T:find("^Cannot charge " .. FOE .. ": "), tips.standee_T)
    end)

    it("C2. a green click charges through the drag's door with the engine's landing", function()
        board()
        Phases.paint_action_targets("A")
        local landing = by_target(Bridge._charge_aid_entries("A")).B.landing
        confirm_click(objects.standee_B)
        assert.are.equal(1, #runs)
        assert.are.equal("B", runs[1].target_id)
        assert.is_near(landing[1], runs[1].dest[1], 1e-9)
        assert.is_near(landing[3], runs[1].dest[3], 1e-9)
        assert.are.equal(0, State.current_activation.ap)
        assert.are.same({}, charge_buttons(), "committed: the Charge buttons are gone")
        assert.is_nil(ring_at(last_lines(), 7, 0, is_red), "committed: the rings are gone")
    end)

    it("C2b. the same end state as a drag dropped on the same landing (the real run, glide included)", function()
        Phases._charge_run = orig_charge_run
        Combat._die_override = 1
        Combat._die_override_persist = true
        local function run(by_click)
            reset_all()
            said, vector_calls, buttons = {}, {}, {}
            local _, obj = board()
            Phases.paint_action_targets("A")
            local landing = by_target(Bridge._charge_aid_entries("A")).B.landing
            if by_click then
                confirm_click(objects.standee_B)
            else
                drop(obj, landing[1], landing[3])
            end
            local u = State.units.A
            local d = State.pending_decision
            return {
                x = u.position[1],
                z = u.position[3],
                ap = State.current_activation and State.current_activation.ap,
                engaged = Engagement.is_engaged_with("A", "B"),
                decision = d and d.type,
                charged = State.current_activation and State.current_activation.charged_this_activation,
            }
        end
        local by_drag = run(false)
        local by_click = run(true)
        assert.are.same(by_drag, by_click)
        assert.is_true(by_click.charged)
        -- The click's standee glides (a walk is running), the drag's was already there.
        assert.truthy(Bridge._standee_walks.standee_A, "the click's standee is gliding, not teleported")
        local held = objects.standee_A.getPosition()
        assert.is_near(0, held.x, 1e-6, "still at the start when the glide begins")
    end)

    it("C2c. a click whose landing also reaches another enemy charges the clicked one, no pick", function()
        charge_menu()
        card_unit("T1", "player2", FOE, { 7, 1, 0.5 })
        card_unit("T2", "player2", FOE, { 7, 1, -0.5 })
        Phases.paint_action_targets("A")
        local e = by_target(Bridge._charge_aid_entries("A")).T2
        e.landing = { 5.9, 1, 0 } -- in reach of both, valid for both
        confirm_click(objects.standee_T2)
        assert.are.equal(1, #runs)
        assert.are.equal("T2", runs[1].target_id)
    end)

    it("C3. the glide's green lane is drawn as the standee starts, stays while it travels, then goes", function()
        Phases._charge_run = orig_charge_run
        Combat._die_override = 1
        Combat._die_override_persist = true
        board()
        confirm_click(objects.standee_B)
        assert.truthy(Bridge._charge_flash and Bridge._charge_flash.state == "ok")
        assert.truthy(Bridge._standee_walks.standee_A, "the glide is running")
        local ls = lanes(Bridge._charge_flash_lines(nil))
        assert.are.equal(2, #ls)
        assert.is_true(is_green(ls[1].color))
        flush()
        assert.is_nil(Bridge._charge_flash, "gone after the glide")
    end)

    it("C4. a red click: nothing changes in State, the chat says why, the red lane and the blocker show", function()
        board()
        Phases.paint_action_targets("A")
        local d_before = State.pending_decision
        local ap_before = State.current_activation.ap
        onUnitTargetClick(objects.standee_T, "Red")
        assert.are.equal(0, #runs)
        assert.are.equal(d_before, State.pending_decision, "no prompt changed")
        assert.are.equal(ap_before, State.current_activation.ap)
        assert.are.same({ 0, 1, 0 }, State.units.A.position)
        assert.are.equal("charge", Phases._action_mode)
        assert.truthy(chat():find("Cannot charge " .. FOE .. ": path blocked by " .. SCREEN, 1, true), chat())
        -- AMENDED S249: 2 -> 3 lines. The refusal also draws the clear line of sight there is (white), so the
        -- player sees the line and that the base cannot follow it; the two lane edges stay red.
        local ls = lanes(last_lines())
        assert.are.equal(3, #ls)
        local red = 0
        for _, l in ipairs(ls) do
            if l.color[1] and is_red(l.color) then -- (the white line is keyed r, g, b)
                red = red + 1
            end
        end
        assert.are.equal(2, red)
        assert.truthy(ring_at(last_lines(), 2.5, 0.6, is_red), "the blocker is outlined")
        -- Leaving Charge mode ends the red lane.
        onToggleChargeMode({ color = "Red" })
        assert.is_nil(Bridge._charge_flash)
        assert.are.equal(0, #lanes(last_lines()))
    end)

    it("C4b. the red lane times out", function()
        board()
        onUnitTargetClick(objects.standee_T, "Red")
        assert.truthy(Bridge._charge_flash)
        flush()
        assert.is_nil(Bridge._charge_flash)
    end)

    it("C5. a stale cached landing is recomputed once, then charged", function()
        board()
        Phases.paint_action_targets("A")
        local e = by_target(Bridge._charge_aid_entries("A")).B
        local good = e.landing
        e.landing = { 0, 1, -6 } -- no enemy in reach there
        confirm_click(objects.standee_B)
        assert.are.equal(1, #runs, "recomputed and charged")
        assert.is_near(good[1], runs[1].dest[1], 1e-9)
    end)

    it("C5b. a stale 'ok' that is no longer chargeable: refused with the reason, nothing spent", function()
        board()
        Phases.paint_action_targets("A")
        local e = by_target(Bridge._charge_aid_entries("A")).T
        e.status, e.landing = "ok", { 5.9, 1, 0 }
        onUnitTargetClick(objects.standee_T, "Red")
        assert.are.equal(0, #runs)
        assert.are.equal(2, State.current_activation.ap)
        assert.truthy(chat():find("Cannot charge " .. FOE .. ": ", 1, true), chat())
    end)

    it("C6. a Single Minded unit: red buttons, the click refused with the door's line", function()
        board()
        State.current_activation.single_minded = true
        Phases.paint_action_targets("A")
        for _, b in ipairs(buttons) do
            assert.are.same(Bridge.CHARGE_BUTTON_BLOCKED_COLOR, b.color)
        end
        onUnitTargetClick(objects.standee_B, "Red")
        assert.are.equal(0, #runs)
        assert.truthy(chat():find("Cannot charge " .. SCREEN .. ": Single Minded: may only move or attack", 1, true))
    end)

    it("C7. buttons go with the rings: the toggle (attack Targets back), the teardown; a bot gets none", function()
        board()
        Phases._action_mode = nil
        onToggleChargeMode({ color = "Red" })
        assert.are.same({ T = true, B = true }, charge_buttons(), "the toggle painted them")
        onToggleChargeMode({ color = "Red" })
        assert.are.same({}, charge_buttons(), "leaving Charge mode cleared them")
        for _, e in ipairs(Bridge._unit_buttons) do
            assert.are_not.equal("charge", e.btn_type)
        end
        onToggleChargeMode({ color = "Red" })
        assert.are.same({ T = true, B = true }, charge_buttons())
        Bridge.hide_movement_range()
        assert.are.same({}, charge_buttons(), "the activation's teardown cleared them")
        -- A bot's activation: none.
        Bridge._movement_range = { unit_id = "A" }
        State.is_bot = function(pk)
            return pk == "player1"
        end
        Phases.paint_action_targets("A")
        assert.are.same({}, charge_buttons())
    end)

    it("C7b. leaving Charge mode restores the attack Target on an enemy in melee reach", function()
        charge_menu()
        card_unit("E", "player2", FOE, { 1.5, 1, 0 })
        Phases.paint_action_targets("A")
        assert.are.same({ E = true }, charge_buttons())
        onToggleChargeMode({ color = "Red" })
        local attack = false
        for _, e in ipairs(Bridge._unit_buttons) do
            if e.unit_id == "E" and e.btn_type == "attack" then
                attack = true
            end
        end
        assert.is_true(attack, "the attack Target is back")
        assert.are.same({}, charge_buttons())
    end)

    it("C8. a bot / agent answer's target_id is still ignored by the drag door (a pick is raised)", function()
        local _, obj = charge_menu()
        card_unit("T1", "player2", FOE, { 7, 1, 0.5 })
        card_unit("T2", "player2", FOE, { 7, 1, -0.5 })
        obj.hold_at(5.9, 1, 0)
        Phases._action_execute({ action = "charge", destination = { 5.9, 1, 0 }, target_id = "T2" })
        assert.are.equal(0, #runs)
        assert.are.equal("action_charge_pick_target", State.pending_decision and State.pending_decision.type)
    end)
end)

-- ======================================================================
describe("S238 R. round 3 (the independent review)", function()
    local orig_check, orig_resolve_ret
    before_each(function()
        orig_check = Engagement.check_retaliation
        orig_resolve_ret = Combat.resolve_retaliation
    end)
    after_each(function()
        Engagement.check_retaliation = orig_check
        Combat.resolve_retaliation = orig_resolve_ret
        State.hot_seat = nil
        _G.Player = nil
    end)

    local function board()
        local uid, obj = charge_menu()
        card_unit("T", "player2", FOE, { 7, 1, 0 })
        card_unit("B", "player2", SCREEN, { 2.5, 1, 0.6 })
        -- S246: a charge may sidestep inside its traced line; an ally clear of
        -- the straight lane closes the gap below B (0.8" between rims, the base is 1")
        card_unit("B2", "player1", SCREEN, { 2.5, 1, -1.3 })
        return uid, obj
    end

    ---An engaged charger: one free hit (from "R"), held until the spec lets it land.
    local function one_retaliator(on_hit)
        Engagement.check_retaliation = function()
            return { retaliators = { "R" } }
        end
        local held = {}
        Combat.resolve_retaliation = function(_, _, cb)
            held.cb = function()
                if on_hit then
                    on_hit()
                end
                cb()
            end
        end
        return held
    end

    it("R1a. with a free hit first, the green lane waits for the move (none while the hit resolves)", function()
        Phases._charge_run = orig_charge_run
        Combat._die_override = 1
        Combat._die_override_persist = true
        board()
        local held = one_retaliator()
        confirm_click(objects.standee_B)
        assert.is_function(held.cb, "the free hit is pending")
        assert.is_nil(Bridge._charge_flash, "no lane before the standee moves")
        assert.is_nil(Bridge._standee_walks.standee_A)
        held.cb()
        assert.truthy(Bridge._charge_flash and Bridge._charge_flash.state == "ok", "drawn as the move starts")
        assert.truthy(Bridge._standee_walks.standee_A, "and the glide with it")
    end)

    it("R1b. a free hit that pushes the charger (Knockback, R-S52-1): no lane, no glide, the menu back", function()
        Phases._charge_run = orig_charge_run
        board()
        local held = one_retaliator(function()
            State.units.A.position = { -1, 1, 0 }
        end)
        confirm_click(objects.standee_B)
        held.cb()
        assert.is_nil(Bridge._charge_flash)
        assert.are.equal(0, #lanes(last_lines()))
        assert.is_nil(Bridge._standee_walks.standee_A)
        assert.truthy(chat():find("Charge interrupted", 1, true))
        assert.are.equal("action_choose_action", State.pending_decision and State.pending_decision.type)
    end)

    it("R2. a stale 'ok' recomputed to blocked: the Charge button turns red with the reason", function()
        board()
        Phases.paint_action_targets("A")
        local e = by_target(Bridge._charge_aid_entries("A")).T
        assert.are.equal("blocked", e.status, "PRECONDITION: T is truly blocked")
        e.status, e.landing = "ok", { 5.9, 1, 0 }
        Phases.paint_action_targets("A")
        local function button_of(guid) -- the latest one painted on it
            local found = nil
            for _, b in ipairs(buttons) do
                if b.guid == guid then
                    found = b
                end
            end
            return found
        end
        assert.are.same(Bridge.CHARGE_BUTTON_OK_COLOR, button_of("standee_T").color, "PRECONDITION: painted green")
        onUnitTargetClick(objects.standee_T, "Red")
        assert.are.equal(0, #runs)
        assert.are.same(Bridge.CHARGE_BUTTON_BLOCKED_COLOR, button_of("standee_T").color)
        assert.truthy(button_of("standee_T").tooltip:find("^Cannot charge "))
    end)

    it("R3. every landing the classification can return is one the click accepts (a sweep)", function()
        local seed = 12345
        local function rnd()
            seed = (seed * 1103515245 + 12345) % 2147483648
            return seed / 2147483648
        end
        local checked = 0
        for layout = 1, 40 do
            reset_all()
            charge_menu()
            local tx, tz = 2 + rnd() * 9, (rnd() - 0.5) * 8
            card_unit("T", "player2", FOE, { tx, 1, tz })
            for k = 1, math.floor(rnd() * 3) do
                local f = 0.3 + rnd() * 0.5
                card_unit("S" .. k, "player2", SCREEN, { tx * f, 1, tz * f + (rnd() - 0.5) * 2.5 })
            end
            if layout % 3 == 0 then
                card_unit("T2", "player2", FOE, { tx + (rnd() - 0.5) * 2, 1, tz + 1.4 })
            end
            for _, eid in ipairs({ "T", "T2", "S1", "S2" }) do
                if State.units[eid] then
                    local ok, dest = Movement.pure_query(Movement.charge_door_landing_any, "A", eid)
                    if ok and dest then
                        checked = checked + 1
                        local okc, acc = Movement.pure_query(Phases.charge_landing_accepts, "A", eid, dest)
                        assert.is_true(
                            okc and acc,
                            "layout " .. layout .. ": " .. eid .. " landing refused by the click"
                        )
                    end
                end
            end
        end
        assert.is_true(checked >= 20, "the sweep reached landings: " .. checked)
    end)

    it("R4. Charge -> Shift: the Charge buttons go at once and the attack Target comes back", function()
        charge_menu()
        card_unit("E", "player2", FOE, { 1.5, 1, 0 })
        Phases._charge_skill_armed = { unit_id = "A", skill_name = "Rushdown" }
        Phases.paint_action_targets("A")
        assert.are.same({ E = true }, charge_buttons(), "PRECONDITION")
        onToggleShiftMode({ color = "Red" })
        assert.are.equal("shift", Phases._action_mode)
        assert.are.same({}, charge_buttons())
        local attack = false
        for _, e in ipairs(Bridge._unit_buttons) do
            attack = attack or (e.unit_id == "E" and e.btn_type == "attack")
        end
        assert.is_true(attack, "the attack Target is back")
        assert.is_nil(Phases._charge_skill_armed, "the arm is dropped as by the Charge toggle")
    end)

    it(
        "R5. a queued menu paints no Charge buttons, keeps the live picker's; a leftover Charge button is not a target",
        function()
            board()
            local resolved = {}
            UI_Decision.resolve = function(p)
                resolved[#resolved + 1] = p
            end
            State.pending_decision = { type = "cleave_attack", player_key = "player1", context = {} }
            Bridge.show_attack_target_buttons({ { unit_id = "T", attack_type = "melee" } }, "cleave")
            Phases.paint_action_targets("A")
            Bridge._render_overlays()
            assert.are.same({}, charge_buttons())
            assert.are.equal(1, #Bridge._unit_buttons, "the Cleave button is untouched")
            -- A leftover Charge button on T while the Cleave pick is live: ignored.
            Bridge._unit_buttons = { { guid = "standee_T", unit_id = "T", attack_type = "melee", btn_type = "charge" } }
            onUnitTargetClick(objects.standee_T, "Red")
            assert.are.equal(0, #resolved, "never answered as a Cleave target")
            assert.is_false(Phases.charge_click("A", "B"), "charge_click refuses off the menu")
            assert.are.equal(0, #runs)
            -- The menu promoted: the render repaints the Charge buttons.
            State.pending_decision = { type = "action_choose_action", player_key = "player1", context = {} }
            Bridge._unit_buttons = {}
            Bridge._render_overlays()
            assert.are.same({ T = true, B = true }, charge_buttons())
        end
    )

    it("R6. renders with nothing changed reuse the classification (no landing search per tick)", function()
        board()
        local calls = 0
        local orig = Movement.charge_targets
        Movement.charge_targets = function(...)
            calls = calls + 1
            return orig(...)
        end
        for _ = 1, 25 do
            Bridge._render_overlays()
        end
        Movement.charge_targets = orig
        assert.are.equal(1, calls)
        assert.are.same({ T = true, B = true }, charge_buttons())
    end)

    it("R7a. online: a click from the wrong colour does nothing", function()
        board()
        State.hot_seat = false
        _G.Player = { Red = { color = "Red", seated = true }, Blue = { color = "Blue", seated = true } }
        State.players.player1.color = "Red"
        Phases.paint_action_targets("A")
        onUnitTargetClick(objects.standee_B, "Blue")
        onUnitTargetClick(objects.standee_T, "Blue")
        assert.are.equal(0, #runs)
        assert.are.equal(2, State.current_activation.ap)
        assert.is_nil(chat():find("Cannot charge", 1, true))
        assert.is_nil(Bridge._charge_flash)
    end)

    it("R7b. a second click while the charge's free hit / die roll is pending changes nothing", function()
        Phases._charge_run = orig_charge_run
        board()
        local held = one_retaliator()
        local execs = 0
        local orig_exec = Phases._action_charge_execute
        Phases._action_charge_execute = function(...)
            execs = execs + 1
            return orig_exec(...)
        end
        confirm_click(objects.standee_B)
        State.pending_decision = { type = "die_roll", player_key = "player1", context = {} }
        onUnitTargetClick(objects.standee_B, "Red")
        onUnitTargetClick(objects.standee_T, "Red")
        Phases._action_charge_execute = orig_exec
        assert.are.equal(1, execs)
        assert.are.equal(0, State.current_activation.ap)
        assert.is_function(held.cb)
        assert.is_nil(chat():find("Cannot charge", 1, true))
    end)

    it("R7c. a click with Rushdown armed: the skill is carried, on_skill_used fires, the arm is spent", function()
        card_unit("A", "player1", "Nar'Tak Bluebane", { 0, 1, 0 }, true)
        State.current_activation = { unit_id = "A", player_key = "player1", ap = 2 }
        State.pending_decision = { type = "action_choose_action", player_key = "player1", context = {} }
        Phases._action_mode = "charge"
        Phases._charge_skill_armed = { unit_id = "A", skill_name = "Rushdown" }
        Bridge._movement_range = { unit_id = "A" }
        card_unit("T", "player2", FOE, { 7, 1, 0 })
        local used = {}
        Events.on("on_skill_used", function(p)
            used[#used + 1] = p.skill_name
        end)
        assert.are.equal("ok", by_target(Bridge._charge_aid_entries("A")).T.status, chat())
        confirm_click(objects.standee_T)
        assert.are.equal(1, #runs)
        assert.are.same({ "Rushdown" }, used)
        assert.is_nil(Phases._charge_skill_armed)
        assert.truthy(chat():find("uses Rushdown", 1, true))
    end)

    -- Owner, live, 2026-12-16: the skills panel's Rushdown button gave no Charge buttons until a unit was moved
    -- by the player. The door painted before the menu was raised again, and the charge aid is on only while the
    -- menu is the live decision.
    it("R7d. arming Rushdown from the skills panel paints the Charge buttons at once, as the toggle does", function()
        card_unit("A", "player1", "Nar'Tak Bluebane", { 0, 1, 0 }, true)
        State.current_phase = "action"
        State.current_activation = { unit_id = "A", player_key = "player1", ap = 2 }
        Bridge._movement_range = { unit_id = "A" }
        card_unit("T", "player2", FOE, { 7, 1, 0 })
        -- as the menu's answer leaves it: the decision resolved, nothing pending, normal mode
        State.pending_decision = nil
        Phases._action_mode = nil
        Phases._action_charge_skill("A", "Rushdown")
        assert.are.equal("action_choose_action", State.pending_decision and State.pending_decision.type, chat())
        assert.are.equal("charge", Phases._action_mode)
        assert.are.same({ unit_id = "A", skill_name = "Rushdown" }, Phases._charge_skill_armed)
        assert.are.same({ T = true }, charge_buttons(), chat())
    end)
end)

-- ======================================================================
describe("S238 P. polish (round 4)", function()
    local function board()
        local uid, obj = charge_menu()
        card_unit("T", "player2", FOE, { 7, 1, 0 })
        card_unit("B", "player2", SCREEN, { 2.5, 1, 0.6 })
        -- S246: a charge may sidestep inside its traced line; an ally clear of
        -- the straight lane closes the gap below B (0.8" between rims, the base is 1")
        card_unit("B2", "player1", SCREEN, { 2.5, 1, -1.3 })
        return uid, obj
    end

    ---The red closed polyline tracing `poly` (corner for corner), or nil.
    local function outline_of(lines, poly)
        for _, ln in ipairs(lines) do
            local pts = ln.points
            if type(pts) == "table" and #pts == #poly + 1 and is_red(ln.color) then
                local same = true
                for i, v in ipairs(poly) do
                    if math.abs(pts[i][1] - v[1]) > 1e-6 or math.abs(pts[i][3] - v[2]) > 1e-6 then
                        same = false
                    end
                end
                if same then
                    return ln
                end
            end
        end
        return nil
    end

    it("P1a. the player-facing charge reasons are short and plain", function()
        board()
        local cases = {
            {
                "could not draw straight line to the point you chose (blocked by B)",
                "path blocked by " .. SCREEN,
            },
            {
                "could not draw straight line to the point you chose (blocked by Astarian Pathways)",
                "path blocked by Astarian Pathways",
            },
            { "could not draw straight line to the point you chose", "path blocked" },
            {
                "no line of sight to target (blocked by Astarian Pathways)",
                "no line of sight (Astarian Pathways in the way)",
            },
            { "no line of sight to target (blocked by B)", "no line of sight (" .. SCREEN .. " in the way)" },
            { "no line of sight to target", "no line of sight" },
            { "obscured by terrain", "no line of sight (Obscuring terrain)" },
            { "destination overlaps obstacle Astarian Pathways", "no room to land (Astarian Pathways)" },
            { "destination overlaps B", "no room to land (" .. SCREEN .. ")" },
            { "would stack on another unit", "no room to land" },
            { "no landing the charge accepts", "no room to land" },
            { "destination off the battlefield", "no room to land (table edge)" },
            { "Charge failed: insufficient AP", "not enough AP" },
            { "insufficient AP", "not enough AP" },
            { "cannot charge: unit can only perform ranged attacks", "ranged attacks only" },
            { "cannot charge: unit has no melee stats", "no melee attack" },
            { "already engaged with target", "already engaged with it" },
            { "target out of charge range", "out of charge range" },
            { 'the landing exceeds 2xSPD (10.40" > 10.00")', "out of charge range" },
            { "Single Minded: may only move or attack", "Single Minded: may only move or attack" },
            { "Rushdown: something", "Rushdown: something" },
            { "a reason nobody mapped", "a reason nobody mapped" },
        }
        for _, c in ipairs(cases) do
            assert.are.equal(c[2], (Movement.plain_charge_reason(c[1])), c[1])
        end
    end)

    it("P1b. the click line, the tooltip and the drag hint use the plain reason", function()
        local _, obj = board()
        Phases.paint_action_targets("A")
        onUnitTargetClick(objects.standee_T, "Red")
        assert.truthy(chat():find("Cannot charge " .. FOE .. ": path blocked by " .. SCREEN, 1, true), chat())
        local tip = nil
        for _, b in ipairs(buttons) do
            if b.guid == "standee_T" then
                tip = b.tooltip
            end
        end
        -- S248 (owner, 2026-12-15): the button says the way round is off the line of sight too
        assert.are.equal(
            "Cannot charge " .. FOE .. ": path blocked by " .. SCREEN .. Movement.CHARGE_OFF_LINE_SUFFIX,
            tip
        )
        assert.truthy(Movement.CHARGE_OFF_LINE_SUFFIX:find("off the line of sight", 1, true))
        assert.truthy(chat():find("off the line of sight", 1, true), chat())
        -- S249: the refusal's flash carries the clear line of sight there is (drawn white beside the red lane)
        assert.are.equal("refused", Bridge._charge_flash.state)
        assert.is_table(Bridge._charge_flash.trace, "a line of sight exists and is shown")
        assert.are.same(Movement.charge_clear_line("A", "T"), Bridge._charge_flash.trace)
        local los =
            Movement.has_los(Bridge._charge_flash.trace[1], Bridge._charge_flash.trace[2], { "standee_A", "standee_T" })
        assert.is_true(los.clear)
        local r = Bridge.charge_preview_compute("A", { 5.9, 1, 0 })
        assert.are.equal("Path blocked by " .. SCREEN, r.text)
        -- The drop's own chat line ("Invalid charge: ...") is unchanged.
        drop(obj, 5.9, 0)
        assert.truthy(chat():find("Invalid charge: could not draw straight line", 1, true), chat())
        -- With the lane clear and one AP: "Not enough AP" on the hint and the ring.
        State.units.B = nil
        State.current_activation.ap = 1
        Bridge._charge_aid = nil
        assert.are.equal("Not enough AP", Bridge.charge_preview_compute("A", { 5.9, 1, 0 }).text)
        assert.are.equal("not enough AP", by_target(Bridge._charge_aid_entries("A")).T.reason)
    end)

    it("P2. Charge buttons are one size on every base; the attack Target is untouched", function()
        Bridge.get_base_radius = function(guid)
            return guid == "standee_T" and 1.182 or 0.591
        end
        Bridge._base_radius_cache = {}
        charge_menu()
        card_unit("T", "player2", FOE, { 7, 1, 0 })
        card_unit("S", "player2", FOE, { 0, 1, 6 })
        State.units.T.base_radius, State.units.S.base_radius, State.units.A.base_radius = nil, nil, nil
        Phases.paint_action_targets("A")
        local by = {}
        for _, b in ipairs(buttons) do
            by[b.guid] = b
        end
        assert.is_table(by.standee_T and by.standee_T.scale, "the big base's button is scaled")
        assert.is_near(0.5, by.standee_T.scale[1], 1e-3)
        assert.is_near(0.5, by.standee_T.scale[3], 1e-3)
        assert.is_near(1, by.standee_S.scale[1], 1e-3)
        -- The attack Target buttons carry no scale (as before).
        buttons = {}
        Bridge.show_attack_target_buttons({ { unit_id = "T", attack_type = "melee" } }, "attack")
        assert.is_nil(buttons[1].scale)
    end)

    it("P3a. a refused click blocked by tall terrain outlines that piece", function()
        charge_menu()
        card_unit("T", "player2", FOE, { 7, 1, 0 })
        local poly = square_terrain("Tall Rock", 3.5, 0, 0.6, "tall")
        onUnitTargetClick(objects.standee_T, "Red")
        assert.truthy(
            chat():find("Cannot charge " .. FOE .. ": no line of sight (Tall Rock in the way)", 1, true),
            chat()
        )
        assert.are.equal("t_Tall Rock", Bridge._charge_flash and Bridge._charge_flash.terrain_id)
        assert.truthy(outline_of(last_lines(), poly), "the piece is outlined in red")
        -- The drag lane too: the per-target gate's line-of-sight refusal names the piece.
        local r = Bridge.charge_preview_compute("A", { 5.9, 1, 0 })
        assert.are.equal("No line of sight (Tall Rock in the way)", r.text)
        assert.are.equal("t_Tall Rock", r.terrain_id)
    end)

    it("P3b. a drag whose landing overlaps terrain outlines that piece", function()
        charge_menu()
        card_unit("T", "player2", FOE, { 7, 1, 0 })
        local poly = square_terrain("Low Wall", 5.9, 1.2, 0.5, "short")
        local r = Bridge.charge_preview_compute("A", { 5.9, 1, 0.3 })
        assert.are.equal("refused", r.state)
        assert.are.equal("No room to land (Low Wall)", r.text)
        assert.are.equal("t_Low Wall", r.terrain_id)
        Bridge._move_preview = { uid = "A", result = r }
        local lines = Bridge._move_preview_lines()
        Bridge._move_preview = nil
        assert.truthy(outline_of(lines, poly))
    end)

    it("P3c. a drag whose lane crosses short terrain outlines that piece", function()
        charge_menu()
        card_unit("T", "player2", FOE, { 7, 1, 0 })
        local poly = square_terrain("Low Wall", 3, 0, 0.4, "short")
        local r = Bridge.charge_preview_compute("A", { 5.9, 1, 0 })
        assert.are.equal("refused", r.state)
        assert.are.equal("Path blocked by Low Wall", r.text)
        assert.are.equal("t_Low Wall", r.terrain_id)
        Bridge._move_preview = { uid = "A", result = r }
        local lines = Bridge._move_preview_lines()
        Bridge._move_preview = nil
        assert.truthy(outline_of(lines, poly))
    end)
end)

-- ======================================================================
describe("S238 Q. arm, then confirm (round 4, P4)", function()
    local attrs
    before_each(function()
        attrs = {}
        _G.UI.setAttribute = function(id, attr, value)
            attrs[id .. "." .. attr] = value
        end
    end)
    after_each(function()
        State.hot_seat = nil
        _G.Player = nil
    end)

    local function board()
        local uid, obj = charge_menu()
        card_unit("T", "player2", FOE, { 7, 1, 0 })
        card_unit("B", "player2", SCREEN, { 2.5, 1, 0.6 })
        -- S246: a charge may sidestep inside its traced line; an ally clear of
        -- the straight lane closes the gap below B (0.8" between rims, the base is 1")
        card_unit("B2", "player1", SCREEN, { 2.5, 1, -1.3 })
        State.pending_decision.context.mode = "charge" -- as the Charge toggle writes it
        Phases.paint_action_targets("A")
        return uid, obj
    end

    local function labels()
        local out = {}
        for _, b in ipairs(buttons) do
            out[b.guid] = b.label -- the latest painted on each standee
        end
        return out
    end

    local function restored()
        assert.is_nil(Bridge._charge_armed, "disarmed")
        assert.is_nil(Bridge._charge_flash, "the held lane is gone")
        assert.are.same({ T = true, B = true }, charge_buttons(), "the normal Charge buttons")
    end

    it(
        "Q1. the first click arms: nothing spent or moved; lane held; only Confirm on the target; the row asks",
        function()
            board()
            local d = State.pending_decision
            onUnitTargetClick(objects.standee_B, "Red")
            assert.are.equal(0, #runs)
            assert.are.equal(2, State.current_activation.ap)
            assert.are.same({ 0, 1, 0 }, State.units.A.position)
            assert.are.equal(d, State.pending_decision)
            assert.are.equal("B", Bridge._charge_armed and Bridge._charge_armed.target_id)
            assert.are.same({ B = true }, charge_buttons(), "only the armed target keeps a button")
            assert.are.equal("Confirm", labels().standee_B)
            assert.are.equal("[CHARGE MODE] | Charge " .. SCREEN .. "?", attrs["enginePromptText.text"])
            assert.are.equal("Confirm", attrs["enginePromptBtn1.text"])
            assert.are.equal("Cancel", attrs["enginePromptBtn2.text"])
            local ls = lanes(last_lines())
            assert.are.equal(2, #ls)
            assert.is_true(is_green(ls[1].color))
            assert.truthy(ring_at(last_lines(), 7, 0, is_red), "the rings stay")
            flush()
            assert.truthy(Bridge._charge_flash and Bridge._charge_flash.state == "armed", "held: no timer")
        end
    )

    it("Q2. the HUD Confirm equals the standee Confirm (the real run)", function()
        Phases._charge_run = orig_charge_run
        Combat._die_override = 1
        Combat._die_override_persist = true
        local function run(hud)
            reset_all()
            said, vector_calls, buttons = {}, {}, {}
            board()
            onUnitTargetClick(objects.standee_B, "Red")
            if hud then
                onDecisionBtn1({ color = "Red" })
            else
                onUnitTargetClick(objects.standee_B, "Red")
            end
            local u = State.units.A
            local d = State.pending_decision
            return {
                x = u.position[1],
                z = u.position[3],
                ap = State.current_activation and State.current_activation.ap,
                engaged = Engagement.is_engaged_with("A", "B"),
                decision = d and d.type,
                charged = State.current_activation and State.current_activation.charged_this_activation,
            }
        end
        local by_standee = run(false)
        local by_hud = run(true)
        assert.are.same(by_standee, by_hud)
        assert.is_true(by_hud.charged)
    end)

    it("Q2b. a second confirm after the first is a no-op", function()
        board()
        onUnitTargetClick(objects.standee_B, "Red")
        onDecisionBtn1({ color = "Red" })
        onDecisionBtn1({ color = "Red" })
        assert.is_false(Phases.charge_confirm())
        onUnitTargetClick(objects.standee_B, "Red")
        assert.are.equal(1, #runs)
    end)

    it("Q3. online: the other colour neither arms nor confirms nor cancels (standee and HUD)", function()
        board()
        State.hot_seat = false
        _G.Player = { Red = { color = "Red", seated = true }, Blue = { color = "Blue", seated = true } }
        State.players.player1.color = "Red"
        onUnitTargetClick(objects.standee_B, "Blue")
        assert.is_nil(Bridge._charge_armed, "Blue does not arm")
        onUnitTargetClick(objects.standee_B, "Red")
        assert.truthy(Bridge._charge_armed)
        onUnitTargetClick(objects.standee_B, "Blue")
        onDecisionBtn1({ color = "Blue" })
        onDecisionBtn2({ color = "Blue" })
        assert.are.equal(0, #runs)
        assert.truthy(Bridge._charge_armed, "Blue does not cancel")
        onDecisionBtn2({ color = "Red" })
        restored()
        onUnitTargetClick(objects.standee_B, "Red")
        onDecisionBtn1({ color = "Red" })
        assert.are.equal(1, #runs)
    end)

    describe("Q4. every cancel path restores the buttons, the row and clears the lane", function()
        local function armed_board()
            board()
            onUnitTargetClick(objects.standee_B, "Red")
            assert.truthy(Bridge._charge_armed, "PRECONDITION: armed")
        end

        it("the HUD Cancel", function()
            armed_board()
            onDecisionBtn2({ color = "Red" })
            restored()
            assert.are.equal(2, State.current_activation.ap)
            assert.are.equal("End Activation", attrs["enginePromptBtn1.text"])
            assert.truthy(tostring(attrs["enginePromptText.text"]):find("Drop unit=Move", 1, true))
        end)

        it("toggling Charge mode off", function()
            armed_board()
            onToggleChargeMode({ color = "Red" })
            assert.is_nil(Bridge._charge_armed)
            assert.is_nil(Bridge._charge_flash)
            assert.are.same({}, charge_buttons())
            assert.are.equal("End Activation", attrs["enginePromptBtn1.text"])
        end)

        it("toggling Shift mode", function()
            armed_board()
            onToggleShiftMode({ color = "Red" })
            assert.is_nil(Bridge._charge_armed)
            assert.is_nil(Bridge._charge_flash)
            assert.are.same({}, charge_buttons())
            assert.are.equal("End Activation", attrs["enginePromptBtn1.text"])
        end)

        it("End Activation", function()
            armed_board()
            UI_Decision.resolve({ action = "end" })
            Bridge._render_overlays()
            assert.is_nil(Bridge._charge_armed)
            assert.is_nil(Bridge._charge_flash)
            assert.are.same({}, charge_buttons())
            assert.are.equal(0, #runs)
        end)

        it("Undo (a new menu decision)", function()
            armed_board()
            State.pending_decision = { type = "action_choose_action", player_key = "player1", context = {} }
            Bridge._render_overlays()
            restored()
        end)

        it("another pending decision appearing", function()
            armed_board()
            State.pending_decision = { type = "die_roll", player_key = "player2", context = {} }
            Bridge._render_overlays()
            assert.is_nil(Bridge._charge_armed)
            assert.is_nil(Bridge._charge_flash)
            assert.are.same({}, charge_buttons())
        end)

        it("picking the charger's standee up", function()
            armed_board()
            Bridge.move_preview_start("standee_A", "A", nil, "charge")
            Bridge.move_preview_stop()
            restored()
        end)

        it("the board changing so the armed landing is no longer accepted", function()
            armed_board()
            local landing = Bridge._charge_armed.landing
            card_unit("X", "player2", SCREEN, { landing[1], 1, landing[3] })
            Bridge._render_overlays()
            assert.is_nil(Bridge._charge_armed)
            assert.is_nil(Bridge._charge_flash)
            assert.truthy(charge_buttons().T, "the normal buttons are back")
            assert.are_not.equal("Confirm", labels().standee_B)
        end)
    end)

    it("Q5a. confirm after the board moved and the target is now refused: nothing spent, disarmed, why", function()
        board()
        onUnitTargetClick(objects.standee_B, "Red")
        local first = Bridge._charge_armed.landing
        -- The board moves without a render: a unit stands on the armed point.
        card_unit("X", "player2", SCREEN, { first[1], 1, first[3] })
        onUnitTargetClick(objects.standee_B, "Red")
        assert.are.equal(0, #runs)
        assert.are.equal(2, State.current_activation.ap)
        assert.is_nil(Bridge._charge_armed)
        assert.truthy(chat():find("Cannot charge " .. SCREEN .. ": ", 1, true), chat())
    end)

    it("Q5b. confirm when the engine's landing has changed: armed again on it, nothing spent", function()
        board()
        onUnitTargetClick(objects.standee_B, "Red")
        local a = Bridge._charge_armed
        local now = by_target(Bridge._charge_aid_entries("A")).B.landing
        a.landing = { now[1] - 0.3, now[2], now[3] } -- what an older classification showed
        onUnitTargetClick(objects.standee_B, "Red")
        assert.are.equal(0, #runs)
        assert.truthy(Bridge._charge_armed, "armed again")
        assert.is_near(now[1], Bridge._charge_armed.landing[1], 1e-9)
        onDecisionBtn1({ color = "Red" })
        assert.are.equal(1, #runs)
        assert.is_near(now[1], runs[1].dest[1], 1e-9)
    end)

    it("Q6. the armed state is never saved", function()
        board()
        onUnitTargetClick(objects.standee_B, "Red")
        local ok, saved = pcall(onSave)
        assert.is_true(ok, tostring(saved))
        assert.is_nil(tostring(saved):find("charge_armed", 1, true))
    end)
end)

-- ======================================================================
describe("S238 L. the click prefers base contact (round 5)", function()
    local function rim_gap(p, tid)
        local t = State.units[tid]
        local dx, dz = p[1] - t.position[1], p[3] - t.position[3]
        return Movement.to_inches(math.sqrt(dx * dx + dz * dz)) - 0.5 - 0.5
    end

    it(
        "L1. contact blocked straight in, reachable round the side: the click arms contact; the bot path is unchanged",
        function()
            charge_menu()
            card_unit("T", "player2", FOE, { 7, 1, 0 })
            -- An ally of the charger stands where the straight-in contact landing would be.
            card_unit("Y", "player1", SCREEN, { 6.2, 1, 0.95 })
            local _, d0, flank0 = Movement.pure_query(function()
                return Movement.charge_door_landing_any("A", "T")
            end)
            assert.is_table(d0, "PRECONDITION: the default search finds a landing")
            local default_gap = rim_gap(d0, "T")
            assert.is_true(
                default_gap > 0.5,
                "PRECONDITION: the default (bot) landing is a reach stop: " .. default_gap
            )
            assert.is_nil(flank0, "the default stays the straight-in reach stop")
            local e = by_target(Bridge._charge_aid_entries("A")).T
            assert.are.equal("ok", e.status)
            assert.is_true(
                rim_gap(e.landing, "T") <= 0.06,
                "the click's landing is base contact: " .. rim_gap(e.landing, "T")
            )
            onUnitTargetClick(objects.standee_T, "Red")
            local a = Bridge._charge_armed
            assert.truthy(a, "armed")
            assert.is_true(rim_gap(a.landing, "T") <= 0.06)
            onUnitTargetClick(objects.standee_T, "Red")
            assert.are.equal(1, #runs)
            assert.is_true(rim_gap(runs[1].dest, "T") <= 0.06)
            -- The bot's function, called as the bot calls it, still returns the reach stop.
            local _, d1 = Movement.pure_query(function()
                return Movement.charge_door_landing_any("A", "T")
            end)
            assert.is_near(d0[1], d1[1], 1e-9)
            assert.is_near(d0[3], d1[3], 1e-9)
        end
    )

    it("L2. no base contact anywhere: armed on the reach stop; the prompt stays 'Charge <name>?'", function()
        local attrs = {}
        _G.UI.setAttribute = function(id, attr, value)
            attrs[id .. "." .. attr] = value
        end
        charge_menu()
        State.pending_decision.context.mode = "charge"
        card_unit("T", "player2", FOE, { 7, 1, 0 })
        -- Six allies of the charger ring the target: every contact point is taken.
        for k, deg in ipairs({ 30, 90, 150, 210, 270, 330 }) do
            local a = math.rad(deg)
            card_unit("R" .. k, "player1", SCREEN, { 7 + math.cos(a) * 1.6, 1, math.sin(a) * 1.6 })
        end
        local e = by_target(Bridge._charge_aid_entries("A")).T
        assert.are.equal("ok", e.status, tostring(e.reason))
        assert.is_true(rim_gap(e.landing, "T") > 0.5, "a reach stop: " .. rim_gap(e.landing, "T"))
        onUnitTargetClick(objects.standee_T, "Red")
        assert.truthy(Bridge._charge_armed)
        assert.are.equal("[CHARGE MODE] | Charge " .. FOE .. "?", attrs["enginePromptText.text"])
    end)

    it("L3. the verdicts do not change: ok iff the default search finds an accepted landing (a sweep)", function()
        local seed = 777
        local function rnd()
            seed = (seed * 1103515245 + 12345) % 2147483648
            return seed / 2147483648
        end
        local seen_ok, seen_red, contact_moved = 0, 0, 0
        for layout = 1, 40 do
            reset_all()
            charge_menu()
            local tx, tz = 2 + rnd() * 9, (rnd() - 0.5) * 8
            card_unit("T", "player2", FOE, { tx, 1, tz })
            for k = 1, math.floor(rnd() * 4) do
                local f = 0.5 + rnd() * 0.6
                card_unit("S" .. k, (k % 2 == 0) and "player2" or "player1", SCREEN, {
                    tx * f + (rnd() - 0.5) * 1.5,
                    1,
                    tz * f + (rnd() - 0.5) * 2.5,
                })
            end
            local entries = by_target(Bridge._charge_aid_entries("A"))
            for eid, e in pairs(entries) do
                local ok_d, d0 = Movement.pure_query(Movement.charge_door_landing_any, "A", eid)
                local expect = false
                if ok_d and d0 then
                    local ok_a, acc = Movement.pure_query(Phases.charge_landing_accepts, "A", eid, d0)
                    expect = ok_a and acc == true
                end
                assert.are.equal(expect, e.status == "ok", "layout " .. layout .. " " .. eid)
                if e.status == "ok" then
                    seen_ok = seen_ok + 1
                    if math.abs(e.landing[1] - d0[1]) + math.abs(e.landing[3] - d0[3]) > 1e-6 then
                        contact_moved = contact_moved + 1
                    end
                else
                    seen_red = seen_red + 1
                end
            end
        end
        assert.is_true(seen_ok >= 10 and seen_red >= 3, seen_ok .. " ok / " .. seen_red .. " red")
        assert.is_true(contact_moved >= 1, "some click landing moved to base contact")
    end)
end)
